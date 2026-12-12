# frozen_string_literal: true

require "test_helper"
require "hegel"

# Ask Ruby which name the Hash actually sees when the block may shadow
# the method parameter. The hint should follow the method's name only.
class MethodMissingTest < Minitest::Test
  include Hegel::Syntax::Methods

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
