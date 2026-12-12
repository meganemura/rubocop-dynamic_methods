# frozen_string_literal: true
# rbs_inline: enabled

module RuboCop
  module Cop
    module DynamicMethods
      # Finds `method_missing`. The methods it answers have no `def` at all,
      # so no search finds them, and no rewrite can list them. Define each
      # method it answers with `def`, or with a call this department can
      # rewrite.
      #
      # When the body looks the method's name up in a Hash held in an
      # instance variable, the offense names that Hash: such a class is
      # usually a record whose keys are known, and `Struct`, `Data.define`,
      # or `attr_reader` lists them. No rewrite is offered, because only the
      # code that fills the Hash knows its keys.
      #
      # @example
      #   # bad
      #   def method_missing(name, *args)
      #     name.end_with?("?") ? @state == name.to_s.chomp("?").to_sym : super
      #   end
      #
      #   # good
      #   def draft? = @state == :draft
      class MethodMissing < Base
        MSG = "Define the methods `method_missing` answers with `def`, so a search for their names finds them." #: String

        LOOKUPS = %i[fetch [] dig].freeze #: Array[Symbol]

        #: (AST::Node node) -> void
        def on_def(node)
          return unless node.method?(:method_missing)

          hash = looked_up_hash(node)
          message = hash ? "#{MSG} It looks the name up in `#{hash}`: when its keys are known, list them with `Struct`, `Data.define`, or `attr_reader`." : MSG
          add_offense(node.loc.name, message:)
        end
        alias on_defs on_def

        private

        # The instance variable a lookup such as `@values.fetch(name)` or
        # `@values[name.to_sym]` reads, where `name` is the first parameter.
        #: (AST::Node node) -> String?
        def looked_up_hash(node)
          param = node.arguments.first
          body = node.body
          return unless param&.arg_type? && body

          name = param.name
          body.each_node(:send, :csend).each do |call|
            receiver = call.receiver
            next unless LOOKUPS.include?(call.method_name) && receiver&.ivar_type?
            next unless names_param?(call.first_argument, name)

            next unless sees_param?(call, node, name) && !replaced_before?(call, node, name)
            next unless lookup_runs_with_name?(call, node, name)

            return receiver.source
          end
          nil
        end

        # A closure reads the captured variable when called. A direct call
        # in the method body gives us a point at which to check it again.
        #: (AST::Node call, AST::Node definition, Symbol name) -> bool
        def lookup_runs_with_name?(call, definition, name)
          call.each_ancestor do |scope|
            return true if scope.equal?(definition)
            next unless %i[block numblock itblock].include?(scope.type) && scope.lambda_or_proc?

            parent = scope.parent
            return false unless parent
            next if invokes?(parent, scope)
            return false unless parent.lvasgn_type? && parent.parent.equal?(definition.body)

            invocation = last_invocation(parent, scope)
            return false unless invocation

            return !replaced_before?(invocation, definition, name)
          end
          false
        end

        # A write that invalidates the name before any call also precedes
        # the last call. If the closure escapes or the local changes, its
        # execution order is unknown.
        #: (AST::Node assignment, AST::Node closure) -> AST::Node?
        def last_invocation(assignment, closure)
          body = assignment.parent
          return unless body&.begin_type?

          local = assignment.children.first
          last = nil #: AST::Node?
          body.each_node(:lvar, :lvasgn, :send, :csend) do |use|
            if use.lvar_type? || use.lvasgn_type?
              next if use.equal?(assignment) || use.children.first != local

              invocation = use.parent
              return unless invocation && invocation.parent.equal?(body) && invokes?(invocation, use, closure)

              last = invocation
            elsif %i[binding eval local_variable_get].include?(use.method_name)
              return
            end
          end
          last
        end

        # An argument or a default may replace the name before the body runs.
        # Only trace plain positional arguments with no code to evaluate.
        #: (AST::Node call, AST::Node receiver, ?AST::Node closure) -> bool
        def invokes?(call, receiver, closure = receiver)
          return false unless %i[send csend].include?(call.type) && call.receiver.equal?(receiver) && %i[call []].include?(call.method_name)
          return false unless call.arguments.all? { literal_argument?(_1) }

          count = call.arguments.size
          strict = closure.send_node.method?(:lambda)
          return !strict || count == closure.children[1] if closure.numblock_type?
          return !strict || count == 1 if closure.type == :itblock

          parameters = closure.arguments.children.reject { _1.type == :shadowarg }
          return false unless parameters.all? { _1.arg_type? || _1.type == :restarg || (_1.type == :optarg && literal_argument?(_1.children.last)) }

          # A proc fills missing arguments with nil and drops extra ones.
          !strict || (count >= parameters.count(&:arg_type?) && (count <= parameters.size || parameters.any? { _1.type == :restarg }))
        end

        #: (AST::Node node) -> bool
        def literal_argument?(node)
          %i[int float str sym true false nil].include?(node.type)
        end

        # Look at earlier siblings on the way to the lookup. A modifier
        # condition runs first even though it is written last, and the
        # targets of a parallel assignment are written after its values.
        #: (AST::Node call, AST::Node definition, Symbol name) -> bool
        def replaced_before?(call, definition, name)
          child = call
          call.each_ancestor do |scope|
            return false if scope.equal?(definition)

            scope.each_child_node do |earlier|
              # Stop at this child, returning the receiver as each_child_node does.
              break scope if earlier.equal?(child)
              next if scope.if_type? && !earlier.equal?(scope.condition)
              next if scope.type == :case && earlier.type == :when
              next if scope.type == :masgn && earlier.type == :mlhs
              next if unused_closure?(earlier, scope, child, name)

              earlier.each_node(:lvasgn) do |write|
                next unless write.children.first == name && sees_param?(write, definition, name)
                # The name arrives as a Symbol, so ||= keeps it and &&=
                # uses the right hand side of the enclosing assignment.
                parent = write.parent
                next if parent&.type == :or_asgn

                value = parent && parent.type == :and_asgn ? parent.children.last : write.expression
                return true unless names_param?(value, name)
              end
            end
            child = scope
          end
          false
        end

        # Storing a closure in a local does not run its body. Any read
        # through the lookup statement may call it or pass it on. Check
        # the whole statement because a modifier can run before the lookup.
        #: (AST::Node assignment, AST::Node scope, AST::Node lookup, Symbol name) -> bool
        def unused_closure?(assignment, scope, lookup, name)
          return false unless scope.begin_type? && assignment.lvasgn_type?

          local = assignment.children.first
          return false if local == name

          value = assignment.expression
          return false unless value && %i[block numblock itblock].include?(value.type) && value.lambda_or_proc?

          stored = false
          scope.each_child_node do |statement|
            unless stored
              stored = statement.equal?(assignment)
              next
            end

            statement.each_node(:lvar, :send, :csend) do |use|
              if use.lvar_type?
                # At the current invocation the body has not run yet. Any
                # earlier invocation still counts, including writes after the lookup.
                next if invokes?(lookup, use, value)

                return false if use.children.first == local
              elsif %i[binding eval local_variable_get].include?(use.method_name)
                return false
              end
            end
            return true if statement.equal?(lookup)
          end
          false
        end

        # A block can shadow the method parameter in its body, but its
        # arguments are not in scope yet in the call that takes the block.
        #: (AST::Node call, AST::Node definition, Symbol name) -> bool
        def sees_param?(call, definition, name)
          child = call
          call.each_ancestor do |scope|
            return true if scope.equal?(definition)
            return false if %i[def defs class module sclass].include?(scope.type)

            return false if scope.block_type? && scope.body.equal?(child) && binds?(scope.arguments, name)

            child = scope
          end
          false
        end

        # Destructured arguments bind their children. A default value can
        # contain a block of its own, whose parameters do not bind here.
        #: (AST::Node node, Symbol name) -> bool
        def binds?(node, name)
          return node.children.first == name unless %i[args mlhs].include?(node.type)

          node.each_child_node.any? { binds?(_1, name) }
        end

        #: (AST::Node? node, Symbol name) -> bool
        def names_param?(node, name)
          return false unless node
          return node.children.first == name if node.lvar_type?
          return names_param?(node.children.first, name) if node.begin_type? && node.children.one?

          block = %i[block numblock itblock].include?(node.type)
          call = block ? node.send_node : node
          return false unless call.send_type?

          case call.method_name
          when :to_s, :to_sym
            !block && !call.arguments? && names_param?(call.receiver, name)
          when :sub, :gsub
            # With just a pattern, gsub returns an enumerator. A replacement
            # argument or a block turns the name into the key.
            string = call.receiver
            return false unless string&.send_type? && string.method?(:to_s)

            call.arguments.size == (block ? 1 : 2) && names_param?(string, name)
          else
            false
          end
        end
      end
    end
  end
end
