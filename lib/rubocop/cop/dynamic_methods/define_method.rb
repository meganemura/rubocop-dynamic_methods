# frozen_string_literal: true
# rbs_inline: enabled

module RuboCop
  module Cop
    module DynamicMethods
      # Finds methods defined with `define_method` or `define_singleton_method`.
      # A search for `def name` does not find them.
      #
      # The autocorrection writes a plain `def` when the result is the same
      # method: the same name, parameters, body, and visibility. That holds
      # for a call directly in a class or module body (or a block Ruby runs as
      # one, such as `Class.new do`), or in an `each` over a
      # literal list there. Otherwise the offense names the reason, and the
      # method is left for a person or an agent to write.
      #
      # With `AllowSingletonMethodOnLocal: true`, a `define_singleton_method`
      # on a local variable or a parameter is not reported. That is how a test
      # or a preview replaces a method on one object: no def can be written for
      # it, and the method it replaces keeps its own def for a search to find.
      #
      # The autocorrection is unsafe: it trusts that `define_method` and
      # `Array#each` are Ruby's own.
      #
      # @example
      #   # bad
      #   %i[draft paid].each do |state|
      #     define_method(:"#{state}?") { @state == state }
      #   end
      #
      #   # good
      #   def draft?
      #     @state == :draft
      #   end
      #
      #   def paid?
      #     @state == :paid
      #   end
      class DefineMethod < Base
        extend AutoCorrector
        include FrozenStringLiteral
        include DynamicMethods::Reporting

        RESTRICT_ON_SEND = %i[define_method define_singleton_method].freeze #: Array[Symbol]

        #: (AST::Node node) -> void
        def on_send(node)
          block = node.block_node
          return unless block || node.arguments?
          return if allowed_local?(node)

          statement = block || node
          report(node, statement) do
            raise RuboCop::DynamicMethods::Rewrite::Refusal, refusal(node) unless block && RuboCop::DynamicMethods::Rewrite.statement?(block)
          end
        end

        private

        #: (AST::Node node) -> bool
        def allowed_local?(node)
          return false unless cop_config["AllowSingletonMethodOnLocal"] && node.method?(:define_singleton_method)

          # A parameter reads as `lvar` too, and it is as local as an assigned one.
          node.receiver&.lvar_type? == true
        end

        #: (AST::Node node) -> String
        def refusal(node)
          receiver = node.receiver
          return "it defines the method on `#{receiver.source}`" if receiver && !receiver.self_type?
          return body_refusal(node.arguments[1]) if node.arguments.size > 1

          "the body is not a block"
        end

        # What a body that is not a literal block is, so the reader knows
        # what a def would have to do instead.
        #: (AST::Node body) -> String
        def body_refusal(body)
          if body.block_pass_type?
            inner = body.children.first
            return "the body is `&#{inner.value.inspect}`, which calls `#{inner.value}` on the method's first argument" if inner&.sym_type?
            # `&` alone forwards the anonymous block of the method around it.
            return "the body is the block given to the method around it (`&`), which the code that runs this passes in" if inner.nil?
            return copied(inner) || "the body is the block in `#{inner.source}`, which the code that runs this passes in"
          end
          return "the body is a lambda, not a block" if body.block_type? && body.send_node.lambda_or_proc?
          copied(body) || "the body is `#{body.source}`, not a block"
        end

        # `Kernel.instance_method(:send)` or `Time.method(:now)`: the method is
        # copied as it is, and a def would be a new method that calls it.
        #: (AST::Node node) -> String?
        def copied(node)
          return unless node.send_type? && %i[instance_method method].include?(node.method_name)

          argument = node.first_argument
          return unless argument

          receiver = node.receiver
          unless %i[sym str].include?(argument.type)
            owner = receiver ? " of `#{receiver.source.delete_prefix("::")}`" : ""
            return "it copies a method#{owner} chosen by `#{argument.source}`, as it is"
          end

          name = argument.value.to_s
          name = "#{receiver.source.delete_prefix("::")}#{node.method?(:instance_method) ? "#" : "."}#{name}" if receiver
          "it copies the method `#{name}` as it is, and a def would be a new method that calls it"
        end
      end
    end
  end
end
