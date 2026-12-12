# frozen_string_literal: true
# rbs_inline: enabled

module RuboCop
  module Cop
    module DynamicMethods
      # Finds code evaluated from a string with `class_eval`, `module_eval`,
      # `instance_eval`, or `eval`. A search for `def name` does not find a
      # method a string defines.
      #
      # The autocorrection writes the defs the string holds in place of the
      # call, when the string is a literal or interpolates only the variable
      # of an `each` over a literal list, holds nothing but defs, and is
      # evaluated on the class whose body calls it. A def from a string eval is
      # public even after a bare `private`, so a call after one is refused.
      # Otherwise the offense says what the string defines, or where the code
      # comes from, and why it was not rewritten.
      #
      # The autocorrection is unsafe: it trusts that `class_eval` and
      # `Array#each` are Ruby's own.
      #
      # @example
      #   # bad
      #   %w[width height].each do |name|
      #     class_eval <<~RUBY, __FILE__, __LINE__ + 1
      #       def #{name} = @size.fetch(:#{name})
      #     RUBY
      #   end
      #
      #   # good
      #   def width = @size.fetch(:width)
      #
      #   def height = @size.fetch(:height)
      class StringEval < Base
        extend AutoCorrector
        include FrozenStringLiteral
        include DynamicMethods::Reporting

        RESTRICT_ON_SEND = %i[class_eval module_eval instance_eval eval].freeze #: Array[Symbol]

        #: (AST::Node node) -> void
        def on_send(node)
          # `instance_eval(&block)` runs a block, whose defs a search finds.
          argument = node.first_argument
          return if node.block_node || !argument || argument.block_pass_type?
          return if node.method?(:eval) && !node.receiver.nil?
          return if node.receiver.nil? && own_method?(node)

          report(node, node) do
            raise RuboCop::DynamicMethods::Rewrite::Refusal, refusal(node) unless RuboCop::DynamicMethods::Rewrite.statement?(node)
          end
        end

        private

        # The lead of a refused offense says what is known about the code:
        # what it evaluates, and what it defines when the string says.
        #: (AST::Node node, ::RuboCop::DynamicMethods::Rewrite::Plan? plan) -> String
        def message_for(node, plan)
          return super if plan

          receiver = node.receiver
          callee = "`#{receiver ? "#{receiver.source}." : ""}#{node.method_name}`"
          code = node.first_argument
          return super unless code

          case code.type
          when :str
            names = defined_names(code.value)
            return "#{callee} evaluates a string that holds no def; run the code without a string, so a reader can search it." if names&.empty?
            return "#{callee} evaluates a string that defines #{names.map { "`#{_1}`" }.join(", ")}; define #{names.size == 1 ? "it" : "them"} with `def`, so a search finds #{names.size == 1 ? "it" : "them"}." if names
          when :dstr
            names = pattern_names(code)
            if names&.any?
              return "#{callee} evaluates a string that defines methods named #{names.map { "`#{_1}`" }.join(", ")}; " \
                     "write them with `def`, so a search finds them."
            end
            part = code.children.find { !_1.str_type? }
            return "#{callee} evaluates a string that interpolates `#{part.source}`, so only running it shows which methods it defines." if part
          end
          "#{callee} evaluates code from `#{code.source.lines.first.strip}`, so only running it shows which methods it defines."
        end

        # The def names of an interpolated string, with each interpolation
        # kept as written, such as `#{name}?`; nil when they cannot be read.
        #: (AST::Node dstr) -> Array[String]?
        def pattern_names(dstr)
          holes = {} #: Hash[String, String]
          # @type var flat: ^(AST::Node) -> String
          flat = lambda do |node|
            node.children.map do |part|
              if part.str_type?
                part.value
              elsif part.dstr_type?
                flat.call(part)
              else
                # `#@name` interpolates a variable without braces.
                key = "zq#{holes.size}zq"
                holes[key] = part.begin_type? ? part.source : "##{part.source}"
                key
              end
            end.join
          end
          names = defined_names(flat.call(dstr))
          names&.map { |name| name.gsub(/zq\d+zq/) { holes.fetch(_1) } }
        end

        # The names of the defs in the code, or nil when it is not Ruby.
        #: (String code) -> Array[String]?
        def defined_names(code)
          parsed = RuboCop::ProcessedSource.new(code, target_ruby_version, "(eval)")
          return unless parsed.valid_syntax?

          parsed.ast&.each_node(:def, :defs)&.map { _1.defs_type? ? "self.#{_1.method_name}" : _1.method_name.to_s } || []
        end

        # A receiverless call of a method the class or module around it
        # defines, such as a private `def eval(node, env)`, calls that method.
        # Only a method self answers to counts: in a method, the other
        # methods of its kind; in the class body, where self is the class, its
        # singleton methods. A def in a nested class answers to another self.
        #: (AST::Node node) -> bool
        def own_method?(node)
          scope = node.each_ancestor(:def, :defs, :class, :module, :sclass).first
          return false if scope.nil? || scope.sclass_type?

          in_body = %i[class module].include?(scope.type)
          owner = in_body ? scope : scope.each_ancestor(:class, :module, :sclass).first
          singleton = !!(in_body || scope.defs_type? || owner&.sclass_type?)
          owner = owner.each_ancestor(:class, :module).first if owner&.sclass_type?
          return false unless owner

          methods_of(owner, singleton:).include?(node.method_name)
        end

        # The names of the methods a class or module body defines directly,
        # `private def a` included: its instance methods, or its singleton
        # methods (`def self.a`, and the defs in `class << self`).
        #: (AST::Node owner, singleton: bool) -> Array[Symbol]
        def methods_of(owner, singleton:)
          statements_of(owner.children.last).flat_map do |statement|
            if statement.sclass_type?
              singleton ? statements_of(statement.children.last).select { _1.type == :def } : []
            else
              (statement.send_type? ? [statement, *statement.arguments] : [statement]).select { _1.type == (singleton ? :defs : :def) }
            end
          end.map(&:method_name)
        end

        #: (AST::Node? body) -> Array[AST::Node]
        def statements_of(body)
          return [] unless body

          body.begin_type? ? body.children : [body]
        end

        #: (AST::Node node) -> String
        def refusal(node)
          receiver = node.receiver
          return "it evaluates the string on `#{receiver.source}`" if receiver && !receiver.self_type?
          return "the rewrite writes out only `class_eval` and `module_eval`" if node.method?(:eval)

          "a def in an `instance_eval` string defines a singleton method, which the rewrite does not write"
        end
      end
    end
  end
end
