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
            return receiver.source if names_param?(call.first_argument, name)
          end
          nil
        end

        #: (AST::Node? node, Symbol name) -> bool
        def names_param?(node, name)
          return false unless node
          return node.children.first == name if node.lvar_type?

          node.send_type? && %i[to_s to_sym].include?(node.method_name) && !node.arguments? && names_param?(node.receiver, name)
        end
      end
    end
  end
end
