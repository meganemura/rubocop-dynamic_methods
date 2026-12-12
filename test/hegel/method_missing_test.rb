# frozen_string_literal: true

require "test_helper"
require "hegel"

# Ask Ruby which name the Hash actually sees when the block may shadow
# the method parameter. The hint should follow the method's name only.
class MethodMissingTest < Minitest::Test
  include Hegel::Syntax::Methods

  def test_the_hash_hint_survives_only_assignments_that_keep_the_name
    Hegel.test(test_cases: 50, seed: 23) do |tc|
      writes = tc.draw(arrays(sampled_from(["name = :fixed", "name = name.to_s", "name = name.to_sym",
                                            "[:x].each { |name| name = :fixed }"]), max_size: 5))
      source = <<~RUBY
        def method_missing(name, *)
          #{writes.join("; ")}
          @fields[name]
          name = :fixed
        end
      RUBY
      record = Class.new { class_eval(source) }.new
      keys = []
      record.instance_variable_set(:@fields, Hash.new { |_hash, key| keys << key.to_s })
      record.order_id
      record.line_id
      message = CopRunner.run(source).offenses.fetch(0).message
      assert_equal keys == %w[order_id line_id], message.include?("@fields"), source
    end
  end

  def test_only_running_the_closure_before_the_lookup_changes_its_key
    Hegel.test(test_cases: 50, seed: 43) do |tc|
      closure = tc.draw(sampled_from(["->", "lambda", "proc"]))
      action = tc.draw(sampled_from(["task.call", "task[]", "task.()", "copy = task; copy.call"]))
      before = tc.draw(booleans)
      after = tc.draw(booleans)
      source = <<~RUBY
        def method_missing(name, *)
          task = #{closure} { name = :fixed }
          #{action if before}
          @fields[name]
          #{action if after}
        end
      RUBY
      record = Class.new { class_eval(source) }.new
      keys = []
      record.instance_variable_set(:@fields, Hash.new { |_hash, key| keys << key })
      record.order_id
      record.line_id
      message = CopRunner.run(source).offenses.fetch(0).message
      assert_equal keys == %i[order_id line_id], message.include?("@fields"), source
    end
  end

  def test_a_deferred_lookup_reads_the_name_at_each_call
    Hegel.test(test_cases: 50, seed: 53) do |tc|
      closure = tc.draw(sampled_from(["->", "lambda", "proc"]))
      actions = tc.draw(arrays(sampled_from(["task.call", "task[]", "task.()", "name = :fixed",
                                            "name = name.to_s", "[:x].each { |name| name = :fixed }"]), max_size: 6))
      source = <<~RUBY
        def method_missing(name, *)
          task = #{closure} { @fields[name] }
          #{actions.join("; ")}
        end
      RUBY
      record = Class.new { class_eval(source) }.new
      keys = []
      record.instance_variable_set(:@fields, Hash.new { |_hash, key| keys << key.to_s })
      record.order_id
      message = CopRunner.run(source).offenses.fetch(0).message
      assert_equal keys.uniq == ["order_id"], message.include?("@fields"), source
    end
  end

  def test_a_call_argument_can_replace_or_shadow_the_captured_name
    Hegel.test(test_cases: 50, seed: 71) do |tc|
      parameter = tc.draw(sampled_from(%w[unused name]))
      argument = tc.draw(sampled_from(["1", ":fixed", "'field'", "true", "nil", "name = :fixed"]))
      source = <<~RUBY
        def method_missing(name, *)
          task = ->(#{parameter}) { @fields[name] }
          task.call(#{argument})
        end
      RUBY
      record = Class.new { class_eval(source) }.new
      keys = []
      record.instance_variable_set(:@fields, Hash.new { |_hash, key| keys << key })
      record.order_id
      message = CopRunner.run(source).offenses.fetch(0).message
      assert_equal keys == [:order_id], message.include?("@fields"), source
    end
  end

  def test_the_hash_hint_follows_the_name_ruby_uses
    Hegel.test(test_cases: 50, seed: 17) do |tc|
      param = tc.draw(sampled_from(%w[name key field]))
      local = tc.draw(sampled_from(%w[name key field]))
      key = tc.draw(sampled_from(['to_s', 'to_s.sub("_", "-")', 'to_s.gsub(/_([a-z])/) { $1.upcase }']))
      source = <<~RUBY
        def method_missing(#{param}, *)
          [:other_field].map { |#{local}| @fields[#{param}.#{key}] }.first
        end
      RUBY
      record = Class.new { class_eval(source) }.new
      record.instance_variable_set(:@fields, Hash.new { |_hash, name| name })
      result = CopRunner.run(source)
      assert_equal source, result.source
      assert_equal record.order_id.start_with?("order"), result.offenses.fetch(0).message.include?("@fields"), source
    end
  end
end
