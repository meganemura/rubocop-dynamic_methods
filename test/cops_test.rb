# frozen_string_literal: true

require "test_helper"

class CopsTest < Minitest::Test
  def messages(source)
    CopRunner.offenses(source).offenses.map { "#{_1.line}: #{_1.message}" }
  end

  def test_define_method_needs_a_literal_block_and_the_current_receiver_to_rewrite
    receivers = { "" => nil, "self." => :self, "Other." => :const }
    bodies = { "(:f) { 1 }" => :block, "(:f, callable)" => nil, "(:f, &body)" => nil }
    receivers.each do |prefix, receiver|
      bodies.each do |suffix, block|
        source = "class A\n  #{prefix}define_method#{suffix}\nend\n"
        ast = RuboCop::ProcessedSource.new(source, 3.4, "test.rb").ast
        call = ast.each_node(:send).find { _1.method?(:define_method) }
        assert_equal [receiver, block], [call.receiver&.type, call.block_node&.type], source
        result = CopRunner.run(source)
        assert_equal 1, result.offenses.size, source
        expected = block && receiver != :const ? "class A\n  def f\n    1\n  end\nend\n" : source
        assert_equal expected, result.source, source
      end
    end
    assert_empty messages("class A\n  define_method\nend\n")
  end

  def test_an_eval_without_an_argument_is_not_a_string_eval
    assert_empty messages("class A\n  class_eval()\n  module_eval()\n  instance_eval()\nend\n")
  end

  def test_a_loop_over_a_frozen_constant_becomes_one_def_per_value
    source = <<~'RUBY'
      # frozen_string_literal: true

      class Order
        STATES = %i[draft paid].freeze

        STATES.each do |state|
          # A predicate per state.
          define_method(:"#{state}?") { @state == state }
        end
      end
    RUBY
    assert_equal ["8: Define `draft?`, `paid?` with `def`, so a search for `def name` finds them."], messages(source)
    assert_equal <<~'RUBY', CopRunner.run(source).source
      # frozen_string_literal: true

      class Order
        STATES = %i[draft paid].freeze

        # A predicate per state.
        def draft?
          @state == :draft
        end

        def paid?
          @state == :paid
        end
      end
    RUBY
  end

  def test_a_block_keeps_its_parameters_comments_and_lines
    source = <<~'RUBY'
      class Cart
        define_method(:total) do |tax = 0.1, *rest, discount: 0, &block| # with tax
          next 0 if @items.empty?

          [1].each { next }
          @items.sum * (1 + tax) - discount
        end
      end
    RUBY
    assert_equal <<~'RUBY', CopRunner.run(source).source
      class Cart
        def total(tax = 0.1, *rest, discount: 0, &block) # with tax
          return 0 if @items.empty?

          [1].each { next }
          @items.sum * (1 + tax) - discount
        end
      end
    RUBY
  end

  def test_a_string_eval_in_a_loop_becomes_its_defs
    source = <<~'RUBY'
      class Box
        { width: 0, height: 1 }.each do |name, index|
          class_eval <<~CODE, __FILE__, __LINE__ + 1
            # Reads #{name}.
            def #{name}
              @size[#{index}]
            end
          CODE
        end
      end
    RUBY
    assert_equal ["3: Define `width`, `height` with `def`, so a search for `def name` finds them."], messages(source)
    assert_equal <<~'RUBY', CopRunner.run(source).source
      class Box
        # Reads width.
        def width
          @size[0]
        end

        # Reads height.
        def height
          @size[1]
        end
      end
    RUBY
  end

  # A comment beside the code that shows one expansion, such as `# def hour`,
  # would name another method on every other def.
  def test_a_string_eval_drops_the_comments_that_show_one_expansion
    source = <<~'RUBY'
      # frozen_string_literal: true

      class Clock
        %w[hour min].each do |name|
          class_eval <<-CODE, __FILE__, __LINE__ + 1
            # Reads the #{name} of the time.
            def #{name}    # def hour
              time.#{name} #   time.hour
            end            # end
          CODE
        end
      end
    RUBY
    assert_equal <<~'RUBY', CopRunner.run(source).source
      # frozen_string_literal: true

      class Clock
        # Reads the hour of the time.
        def hour
          time.hour
        end

        # Reads the min of the time.
        def min
          time.min
        end
      end
    RUBY
  end

  # A directive tells RDoc or RuboCop about the line, not about one expansion.
  def test_a_directive_beside_code_in_a_string_eval_stays_on_each_def
    source = <<~'RUBY'
      class Clock
        %w[hour min].each do |name|
          class_eval <<-CODE, __FILE__, __LINE__ + 1
            def #{name} # :nodoc:
              time.#{name} # steep:ignore
            end
          CODE
        end
      end
    RUBY
    assert_equal <<~'RUBY', CopRunner.run(source).source
      class Clock
        def hour # :nodoc:
          time.hour # steep:ignore
        end

        def min # :nodoc:
          time.min # steep:ignore
        end
      end
    RUBY
  end

  def test_a_block_that_opens_a_class_is_a_class_body
    source = <<~'RUBY'
      Point = Struct.new(:x, :y) do
        %i[x y].each do |axis|
          define_method(:"#{axis}?") { !self[axis].nil? }
        end
      end

      Point.class_eval do
        define_method(:origin?) { x.zero? && y.zero? }
      end
    RUBY
    assert_equal <<~'RUBY', CopRunner.run(source).source
      Point = Struct.new(:x, :y) do
        def x?
          !self[:x].nil?
        end

        def y?
          !self[:y].nil?
        end
      end

      Point.class_eval do
        def origin?
          x.zero? && y.zero?
        end
      end
    RUBY
  end

  def test_a_define_method_given_to_private_becomes_private_def
    source = <<~'RUBY'
      class Gate
        private define_method(:secret) { 1 }
        protected define_method(:check) { |x|
          x > 1
        }
      end
    RUBY
    assert_equal <<~'RUBY', CopRunner.run(source).source
      class Gate
        private def secret
          1
        end
        protected def check(x)
          x > 1
        end
      end
    RUBY
  end

  def test_a_singleton_method_becomes_a_def_on_self
    source = "class Config\n  define_singleton_method(:load) { |path| new(path) }\nend\n"
    assert_equal "class Config\n  def self.load(path)\n    new(path)\n  end\nend\n", CopRunner.run(source).source
  end

  def test_unrolling_a_loop_preserves_blank_lines_in_the_method
    source = <<~'RUBY'
      class Items
        [:name].each do |key|
          define_method(key) do
            value = fetch(key)

            value.to_s
          end
        end
      end
    RUBY
    assert_equal <<~'RUBY', CopRunner.run(source).source
      class Items
        def name
          value = fetch(:name)

          value.to_s
        end
      end
    RUBY
  end

  def test_a_loop_that_also_calls_alias_method_and_private_is_unrolled
    source = <<~'RUBY'
      class Matchers
        %i[equal match].each do |kind|
          define_method("assert_#{kind}") { |x| [kind, x] }
          alias_method "refute_#{kind}", "assert_#{kind}"
          private kind
        end
      end
    RUBY
    assert_equal <<~'RUBY', CopRunner.run(source).source
      class Matchers
        def assert_equal(x)
          [:equal, x]
        end

        alias_method :refute_equal, :assert_equal
        private :equal

        def assert_match(x)
          [:match, x]
        end

        alias_method :refute_match, :assert_match
        private :match
      end
    RUBY
  end

  def test_a_loop_over_an_unfrozen_constant_or_its_keys_is_unrolled
    source = <<~'RUBY'
      class Route
        VERBS = %i[get post]
        SIZES = { small: 1 }

        def verbs = VERBS

        VERBS.each { |verb| define_method("#{verb}?") { verb } }
        SIZES.keys.each { |size| define_method(size) { size } }
      end
    RUBY
    assert_equal <<~'RUBY', CopRunner.run(source).source
      class Route
        VERBS = %i[get post]
        SIZES = { small: 1 }

        def verbs = VERBS

        def get?
          :get
        end

        def post?
          :post
        end
        def small
          :small
        end
      end
    RUBY
  end

  def test_a_define_method_in_an_if_branch_is_rewritten_in_place
    source = <<~'RUBY'
      class Store
        unless method_defined?(:size)
          define_method(:size) { @items.size }
        end
      end
    RUBY
    assert_equal <<~'RUBY', CopRunner.run(source).source
      class Store
        unless method_defined?(:size)
          def size
            @items.size
          end
        end
      end
    RUBY
  end

  def test_a_macro_call_in_the_same_body_becomes_the_defs_the_macro_makes
    source = <<~'RUBY'
      # frozen_string_literal: true

      class Example
        def self.delegate_to_metadata(key)
          define_method(key) { @metadata[key] }
        end

        # The file it was defined in.
        delegate_to_metadata :file_path
        delegate_to_metadata :line_number
      end
    RUBY
    assert_equal <<~'RUBY', CopRunner.run(source).source
      # frozen_string_literal: true

      class Example
        def self.delegate_to_metadata(key)
          define_method(key) { @metadata[key] }
        end

        # The file it was defined in.
        def file_path
          @metadata[:file_path]
        end
        def line_number
          @metadata[:line_number]
        end
      end
    RUBY
  end

  REFUSALS = {
    "class A\n  define_method(:f) { [<<~A, <<~B] }\n    a\n  A\n    b\n  B\nend\n" =>
      "the block holds a string that spans lines, which moving the code would change",
    "class A\n  define_method(:a, instance_method())\nend\n" =>
      "the body is `instance_method()`, not a block",
    "define_method(:a) { 1 }\n" =>
      "it is not called directly in a class or module body, or a block that opens one",
    "class A\n  x = 1\n  define_method(:a) { x }\nend\n" =>
      "the block shares the local `x` with the code around it",
    "class A\n  define_method(:a, instance_method(:b))\nend\n" =>
      "it copies the method `b` as it is, and a def would be a new method that calls it",
    "class A\n  define_method(:inspect, ::Kernel.instance_method(:inspect))\nend\n" =>
      "it copies the method `Kernel#inspect` as it is, and a def would be a new method that calls it",
    "class A\n  NAMES.each { |m| define_method(m, ::Kernel.instance_method(m)) }\nend\n" =>
      "it copies a method of `Kernel` chosen by `m`, as it is",
    "class A\n  define_method(:a, &block)\nend\n" =>
      "the body is the block in `block`, which the code that runs this passes in",
    "class A\n  def self.make(&)\n    define_method(:a, &)\n  end\nend\n" =>
      "the body is the block given to the method around it (`&`), which the code that runs this passes in",
    "class A\n  define_method(:mu_pp, &:pretty_inspect)\nend\n" =>
      "the body is `&:pretty_inspect`, which calls `pretty_inspect` on the method\x27s first argument",
    "class A\n  define_method(:a, -> { 1 })\nend\n" =>
      "the body is a lambda, not a block",
    "class A\n  define_method(:a, other)\nend\n" =>
      "the body is `other`, not a block",
    "class A\n  klass.define_method(:a) { 1 }\nend\n" =>
      "it defines the method on `klass`",
    "class A\n  define_method(:a) { _1 }\nend\n" =>
      "the block uses numbered parameters",
    "class A\n  define_method(:a) { super }\nend\n" =>
      "the block calls `super` with no arguments, which raises in a block given to define_method",
    "class A\n  define_method(:a) { binding }\nend\n" =>
      "the block calls `binding`, which sees the locals around the block",
    "class A\n  def self.make(name)\n    define_method(name) { 1 }\n  end\nend\n" =>
      "it runs inside the method `make`, and only its callers know which module and names it defines; " \
      "no call in this class body gives it literal arguments",
    "class A\n  def self.make(name)\n    define_method(name) { 1 }\n  end\n\n  private\n\n  make :a\nend\n" =>
      "it follows a bare `private`, and a def from a method such as `make` stays public",
    "class A\n  def self.make(name)\n    define_method(name) { yield }\n  end\n\n  make(:a) { 1 }\n  make :b\nend\n" =>
      "the block uses `yield`",
    "class A\n  def make(name)\n    define_method(name) { 1 }\n  end\nend\n" =>
      "it runs inside the method `make`, and only its callers know which module and names it defines",
    "class A\n  def self.define_roles(types)\n    types.each do |type|\n      define_method(type) { type }\n    end\n  end\nend\n" =>
      "it runs inside the method `define_roles`, and only its callers know which module and names it defines",
    "class A\n  %i[a].each do |n|\n    %i[b c].each { |m| define_method(m) { 1 } }\n  end\nend\n" =>
      "the loop sits inside the loop `%i[a].each`, and only an `each` directly in the class body is written out",
    "module Ext\n  included do\n    %i[a].each { |n| define_method(n) { 1 } }\n  end\nend\n" =>
      "the loop is inside `included do`, and only the code that runs the block knows which module it defines on",
    "module Ext\n  included do\n    define_method(:x) { 1 }\n  end\nend\n" =>
      "it is inside `included do`, and only the code that runs the block knows which module it defines on",
    "def self.build(name)\n  Class.new do\n    define_method(:label) { name }\n  end\nend\n" =>
      "the block shares the local `name` with the code around it",
    "class A\n  NAMES.each { |n| define_method(n) { 1 } }\nend\n" =>
      "the loop runs over `NAMES`, which this class body does not set once before the loop",
    "class A\n  NAMES = %i[a]\n  include B\n  NAMES.each { |n| define_method(n) { 1 } }\nend\n" =>
      "`NAMES` is not frozen, and `include B` runs between its assignment and the loop",
    "class A\n  NAMES = %i[a]\n  NAMES.each do |n|\n    NAMES << :b\n    define_method(n) { 1 }\n  end\nend\n" =>
      "`NAMES` is not frozen, and the loop names it, so it could grow while the loop runs",
    "class A\n  B::NAMES.each { |n| define_method(n) { 1 } }\nend\n" =>
      "the loop runs over `B::NAMES`, a constant of another module, which another file can change",
    "class A\n  %w[a b].each { |n| define_method(:x) { n } }\nend\n" =>
      "the block reads the string \"a\", which is one shared object only under `# frozen_string_literal: true`",
    "class A\n  [1.5].each { |n| define_method(:x) { n } }\nend\n" =>
      "the list holds `1.5`, which is not a symbol, string, small integer, nil, true, or false",
    "class A\n  %i[a].each do |n|\n    x = n\n    define_method(n) { 1 }\n  end\nend\n" =>
      "the loop assigns the local `x`, which each run starts afresh",
    "class A\n  %i[a].each do |n|\n    private\n    define_method(n) { 1 }\n  end\nend\n" =>
      "the loop calls a bare `private`, which a class body scopes differently",
    "class A\n  %i[a].each do |n|\n    define_method(n) { 1 }\n    next if n == :a\n  end\nend\n" =>
      "the loop uses `next`",
    "class A\n  %i[a b].each do |n|\ndefine_method(n) do\n@x == n\nend\n  end\nend\n" =>
      "the definition is not indented under the loop",
    "class A\n  define_method(:\"two words\") { 1 }\nend\n" =>
      "`two words` cannot be written after `def`",
    "class A\n  private\n\n  class_eval \"def a; end\"\nend\n" =>
      "it follows a bare `private`, and a def from a string eval stays public",
    "class A\n  class_eval \"attr_reader :a\"\nend\n" =>
      "the string does more than define methods",
    "class A\n  class_eval \"def a = __LINE__\"\nend\n" =>
      "the string reads `__LINE__`, `__FILE__`, `__dir__`, or `Module.nesting`, which name the eval",
    "# frozen_string_literal: true\n\nclass A\n  class_eval \"def a = 'x'\"\nend\n" =>
      "the string's code holds the string literal 'x', which `# frozen_string_literal:` would treat differently in this file",
    "class A\n  class_eval \"def a; end\", note(\"a.rb\")\nend\n" =>
      "the call also passes `note(\"a.rb\")`, which would no longer run",
    "class A\n  class_eval code\nend\n" =>
      "`class_eval` is not given a string literal",
    "class A\n  instance_eval \"def a; end\"\nend\n" =>
      "a def in an `instance_eval` string defines a singleton method, which the rewrite does not write",
    "class A\n  record.instance_eval \"def a; end\"\nend\n" =>
      "it evaluates the string on `record`",
    "class A\n  if x\n    private\n    define_method(:a) { 1 }\n  end\nend\n" =>
      "the `if` around it calls a bare visibility method",
    "eval \"def a; end\"\n" =>
      "the rewrite writes out only `class_eval` and `module_eval`",
    "class A\n  define_method(:a)\nend\n" =>
      "the body is not a block",
    "class A\n  x = define_method(:a) { 1 }\nend\n" =>
      "it is not called directly in a class or module body, or a block that opens one",
    "class A < define_method(:a) { 1 }\n  def b; end\nend\n" =>
      "it is not called directly in a class or module body, or a block that opens one",
    "class A < define_method(:a) { 1 }\nend\n" =>
      "it is not called directly in a class or module body, or a block that opens one",
    "class << define_method(:a) { 1 }\n  def b; end\nend\n" =>
      "it is not called directly in a class or module body, or a block that opens one",
    "class A < class_eval(\"def a; end\")\n  def b; end\nend\n" =>
      "it is not called directly in a class or module body, or a block that opens one",
    "class A < %i[a].each { |n| define_method(n) { 1 } }\n  def b; end\nend\n" =>
      "it is not called directly in a class or module body, or a block that opens one",
    "class A < def self.m(n) = define_method(n) { 1 }\n  m :x\nend\n" =>
      "it is not called directly in a class or module body, or a block that opens one",
    "class A\n  %i[a].each do |n| define_method(n) do\n    1\n  end\n  end\nend\n" =>
      "the loop starts a definition on its own line",
    "class A\n  def self.flag(n)\n    define_method(n) { 1 }\n  end\n  prepend Module.new\n  flag :a\nend\n" =>
      "the class prepends a module or opens its singleton class, which could take the call",
    "class A\n  class << self\n    def flag(n)\n      define_method(n) { X }\n    end\n  end\n  flag :a\nend\n" =>
      "the method `flag` sits in `class << self` and names a constant, which a def in the class body would look up elsewhere",
    "class A\n  %i[a].each do |n|\n    [1].map { |n| n }\n    define_method(n) { 1 }\n  end\nend\n" =>
      "a block in the loop reuses the name `n`",
    "class A\n  %i[a].each do |n|\n    def x; end\n    define_method(n) { 1 }\n  end\nend\n" =>
      "the loop holds a def, which cannot see its locals",
    "class A\n  %i[a].each do |n|\n    class B; end\n    define_method(n) { 1 }\n  end\nend\n" =>
      "the loop opens a class or module, which cannot see its locals",
    "class A\n  %i[a].each do |n|\n    X = 1\n    define_method(n) { 1 }\n  end\nend\n" =>
      "the loop assigns a constant",
    "class A\n  def self.flag(n)\n    yield\n    define_method(n) { 1 }\n  end\n  flag :a\nend\n" =>
      "the method uses `yield`",
    "class A\n  def self.flag(n)\n    p __method__\n    define_method(n) { 1 }\n  end\n  flag :a\nend\n" =>
      "the method `flag` reads `__method__`, which is nil in a class body",
    "class A\n  %i[a].each do |n|\n    define_method(n) { 1 }\n    [1].each { define_method(:b) { 2 } }\n  end\nend\n" =>
      "the loop calls `define_method` inside `[1].each { define_method(:b) { 2 } }`",
    "class A\n  %i[c d].each do |n|\n    private define_method(n) { 3 }\n  end\nend\n" =>
      "the loop passes `define_method` to `private`",
    "class A\n  %i[a].each do |*n|\n    define_method(n) { 1 }\n  end\nend\n" =>
      "the loop takes parameters other than plain names",
    "class A\n  names.each do |n|\n    define_method(n) { 1 }\n  end\nend\n" =>
      "the loop runs over `names`, which is not a literal list",
    "class A\n  define_method(:a) { X = 1 }\nend\n" =>
      "the block assigns a constant, which a def cannot",
    "class A\n  define_method(:a) do\n    class B; end\n  end\nend\n" =>
      "the block opens a class or module, which a def cannot",
    "class A\n  define_method(:a) do\n    def b; end\n  end\nend\n" =>
      "the block holds a def",
    "class A\n  define_method(:a) do\n    break 1\n  end\nend\n" =>
      "the block uses `break` outside a loop",
    "class A\n  %i[a].each do |n|\n    define_method(n) do\n      \"x\n      y\"\n    end\n  end\nend\n" =>
      "the block holds a string that spans lines, which moving the code would change",
    "class A\n  class_eval \"def a; \#{@x}; end\"\nend\n" =>
      "the string interpolates `\#{@x}`, which is not a loop variable over literals",
    "class A\n  class_eval \"def a; \#@x; end\"\nend\n" =>
      "the string holds `@x`",
    "class A\n  define_method(name) { 1 }\nend\n" =>
      "its name comes from `name`",
    "class A\n  class_eval <<~R; x = 1\n    def a; end\n  R\nend\n" =>
      "code follows the heredoc's opening line"
  }.freeze

  def test_a_refused_rewrite_names_its_reason_and_changes_nothing
    REFUSALS.each do |source, reason|
      offense = CopRunner.offenses(source).offenses.reject { _1.cop_name == "DynamicMethods/MethodMissing" }.first
      assert offense&.message&.end_with?(" Not autocorrected: #{reason}."), "#{source}\n#{offense&.message}"
      if offense.cop_name == "DynamicMethods/DefineMethod"
        assert offense.message.start_with?("Define this method with `def`, so a search for its name finds it."), offense.message
      end
      assert_equal source, CopRunner.run(source).source
    end
  end

  # A string eval that is not rewritten says what it evaluates, since most
  # such code defines no method in sight.
  STRING_LEADS = {
    "class A\n  eval \"def \#{prefix}_\" \"\#@name; end\"\nend\n" =>
      "`eval` evaluates a string that defines methods named `\#{prefix}_\#@name`; write them with `def`, so a search finds them.",
    "class A\n  class_eval \"\"\nend\n" =>
      "`class_eval` evaluates a string that holds no def; run the code without a string, so a reader can search it.",
    "class A\n  instance_eval \"def a; end\"\nend\n" =>
      "`instance_eval` evaluates a string that defines `a`; define it with `def`, so a search finds it.",
    "class A\n  class_eval \"attr_reader :a\"\nend\n" =>
      "`class_eval` evaluates a string that holds no def; run the code without a string, so a reader can search it.",
    "class A\n  klass.class_eval code\nend\n" =>
      "`klass.class_eval` evaluates code from `code`, so only running it shows which methods it defines.",
    "class A\n  eval \"def \#{name}?; end\"\nend\n" =>
      "`eval` evaluates a string that defines methods named `\#{name}?`; write them with `def`, so a search finds them.",
    "class A\n  class_eval \"def \#@name; end\"\nend\n" =>
      "`class_eval` evaluates a string that defines methods named `\#@name`; write them with `def`, so a search finds them.",
    "class A\n  eval \"\#{code}\"\nend\n" =>
      "`eval` evaluates a string that interpolates `\#{code}`, so only running it shows which methods it defines."
  }.freeze

  def test_a_refused_string_eval_says_what_it_evaluates
    STRING_LEADS.each do |source, lead|
      message = CopRunner.offenses(source).offenses.first&.message
      assert message&.start_with?("#{lead} Not autocorrected: "), "#{source}\n#{message}"
    end
  end

  def test_method_missing_is_reported
    assert_equal ["2: Define the methods `method_missing` answers with `def`, so a search for their names finds them."],
                 messages("class A\n  def method_missing(name, *) = super\nend\n")
  end

  def test_method_missing_recognizes_substitutions_on_the_name_without_rewriting
    [
      'name.to_s.gsub(/_([a-z])/) { $1.upcase }',
      'name.to_s.gsub(/_./) { _1.upcase }',
      'name.to_s.gsub(/_./) { it.upcase }',
      'name.to_s.sub(/!$/, "").to_sym',
      'name.to_s.gsub(/a/, &:upcase)'
    ].each do |key|
      source = "class A\n  def method_missing(name, *) = wrap(@values[#{key}])\nend\n"
      result = CopRunner.run(source)
      assert_equal source, result.source
      assert_includes result.offenses.fetch(0).message, "in `@values`", key
    end
  end

  def test_method_missing_does_not_hint_about_a_replaced_name
    [
      "name = :fixed; @values[name]",
      "combine(name = :fixed, @values[name])",
      "name = :fixed; wrap(@values[name])",
      "name &&= :fixed; @values[name]",
      "name = :fixed; name = name.to_s; @values.fetch(name)",
      "name, other = [:fixed, 0]; @values[name]",
      "[:fixed].each { |key| name = key }; @values[name]",
      "@values[name] if (name = :fixed)"
    ].each do |body|
      assert_equal ["2: #{MISSING}"], messages("class A\n  def method_missing(name, *); #{body}; end\nend\n"), body
    end
    [
      "@values[name]; name = :fixed",
      "combine(@values[name], name = :fixed)",
      "name = @values[name]",
      "name, other = @values[name]",
      "name ||= :fixed; @values[name]",
      "name = name.to_s; @values[name]",
      "name = (name.to_s); @values[name]",
      "name &&= name.to_s; @values[name]",
      "case name; when :x; name = :fixed; else; @values[name]; end",
      "[:x].each { |name| name = :fixed }; @values[name]",
      "if name == :x; name = :fixed; else; @values[name]; end"
    ].each do |body|
      assert_includes messages("class A\n  def method_missing(name, *); #{body}; end\nend\n").first, "in `@values`", body
    end
  end

  def test_method_missing_distinguishes_storing_a_lambda_from_using_it
    [
      "task = -> { name = :fixed }; @values[name]",
      "task = :old; log(task); task = -> { name = :fixed }; @values[name]",
      "task = lambda { name = :fixed }; @values.fetch(name); task.call",
      "task = proc { name = :fixed }; name = name.to_s; @values[name]",
      "task = -> { name = :fixed }; @values[name] if ready?"
    ].each do |body|
      assert_includes messages("class A\n  def method_missing(name, *); #{body}; end\nend\n").first, "in `@values`", body
    end
    [
      "task = -> { name = :fixed }; task.call; @values[name]",
      "task = -> { name = :fixed }; @values[name] if task.call",
      "task = -> { name = :fixed }; other = task; other.call; @values[name]",
      "task = -> { name = :fixed }; run(&task); @values[name]",
      "task = -> { name = :fixed }; consume(task); @values[name]",
      "task = -> { name = :fixed }; binding.local_variable_get(:task).call; @values[name]",
      "task = -> { name = :fixed }; name = :fixed; @values[name]",
      "task = [1].each { name = :fixed }; @values[name]",
      "name = -> { name = :fixed }; @values[name]"
    ].each do |body|
      assert_equal ["2: #{MISSING}"], messages("class A\n  def method_missing(name, *); #{body}; end\nend\n"), body
    end
  end

  def test_method_missing_checks_the_name_when_the_lookup_runs
    [
      "task = -> { @values[name] }; task.call; name = :fixed",
      "task = -> { @values[name]; name = :fixed }; task.call",
      "task = lambda { @values.fetch(name) }; name = name.to_s; task[]",
      "task = proc { @values[name] }; [:x].each { |name| name = :fixed }; task.()",
      "task = -> { @values[name] }; task.call; task&.call",
      "-> { @values[name] }.call"
    ].each do |body|
      assert_includes messages("class A\n  def method_missing(name, *); #{body}; end\nend\n").first, "in `@values`", body
    end
    [
      "task = -> { @values[name] }; name = :fixed; task.call",
      "task = -> { @values[name]; name = :fixed }; task.call; task.call",
      "task = -> { -> { @values[name] }.call }; name = :fixed; task.call",
      "task = proc { @values[name] }; task.call; name = :fixed; task[]",
      "task = lambda { @values[name] }; pass(task); task.call",
      "task = -> { @values[name] }; task = -> { nil }; task.call",
      "task = -> { @values[name] }; [proc {}].each { |task| task.call }",
      "task = -> { @values[name] }; task.call if (name = :fixed)",
      "task = -> { @values[name] }; task.call(name = :fixed)",
      "task = -> { @values[name] }; nil",
      "pass(-> { @values[name] })"
    ].each do |body|
      assert_equal ["2: #{MISSING}"], messages("class A\n  def method_missing(name, *); #{body}; end\nend\n"), body
    end
  end

  def test_method_missing_distinguishes_literal_arguments_from_writes_and_shadowing
    [
      "task = ->(unused) { @values[name] }; task.call(1)",
      "task = lambda { |a, b| @values[name] }; task[:key, 'value']",
      "task = proc { |unused| @values[name] }; task&.call(false, nil)",
      "->(unused) { @values[name] }.call(true)",
      "task = ->(a, b = 2) { @values[name] }; task.call(1)",
      "task = ->(*items) { @values[name] }; task.call(1, 2)",
      "task = -> { [_1, @values[name]] }; task.call(1)",
      "task = -> { [it, @values[name]] }; task.call(1)",
      "task = ->(unused) { @values[name]; name = :fixed }; task.(1)"
    ].each do |body|
      assert_includes messages("class A\n  def method_missing(name, *); #{body}; end\nend\n").first, "in `@values`", body
    end
    [
      "task = ->(unused) { @values[name] }; task.call(name = :fixed)",
      "task = ->(name) { @values[name] }; task.call(:fixed)",
      "task = ->(unused) { @values[name] }; task.call",
      "task = ->(unused) { @values[name] }; task.call(1, 2)",
      "task = ->(a, *items) { @values[name] }; task.call",
      "task = -> { [_2, @values[name]] }; task.call(1)",
      "task = -> { [it, @values[name]] }; task.call",
      "task = ->(unused = (name = :fixed)) { @values[name] }; task.call",
      "task = ->(a, b) { @values[name] }; task.call(1, name = :fixed)",
      "task = ->(unused) { @values[name] }; task.call(1); name = :fixed; task[2]",
      "->(unused) { @values[name] }.call(name = :fixed)"
    ].each do |body|
      assert_equal ["2: #{MISSING}"], messages("class A\n  def method_missing(name, *); #{body}; end\nend\n"), body
    end
  end

  def test_method_missing_follows_the_parameter_only_in_its_own_scope
    [
      '@values[name.to_s.gsub(/_./)]',
      '@values[name.gsub(/a/, "b")]',
      '@values["other".gsub(/x/) { name.to_s }]',
      '[:x].map { |name| @values[name] }',
      '[:x].map { |; name| @values[name] }',
      '[[:x]].map { |(name, other)| @values[name] }',
      'def another(name) = @values[name]'
    ].each do |body|
      assert_equal ["2: #{MISSING}"], messages("class A\n  def method_missing(name, *)\n    #{body}\n  end\nend\n"), body
    end
    [
      '[:x].map { |entry| @values[name] }',
      '[:x].map { |entry = proc { |name| name }| @values[name] }',
      '@values[name].map { |name| name }'
    ].each do |body|
      assert_includes messages("class A\n  def self.method_missing(name, *) = #{body}\nend\n").first, "in `@values`", body
    end
  end

def test_a_method_missing_that_looks_its_name_up_in_a_hash_names_the_hash
  hint = "Define the methods `method_missing` answers with `def`, so a search for their names finds them. " \
         "It looks the name up in `@values`: when its keys are known, list them with `Struct`, `Data.define`, or `attr_reader`."
  {
    "def method_missing(name, *); end" => CopsTest::MISSING,
    "def method_missing(name, *) = @values.fetch(name)" => hint,
    "def method_missing(name, *args)\n    @values.key?(name) ? @values[name.to_sym] : super\n  end" => hint,
    "def method_missing(name, *) = @values.dig(name.to_s, :value)" => hint,
    "def method_missing(name, *) = @values.fetch(:fixed)" => CopsTest::MISSING,
    "def method_missing(name, *) = values.fetch(name)" => CopsTest::MISSING,
    "def method_missing(*) = @values.fetch(:a)" => CopsTest::MISSING
  }.each do |method, message|
    assert_equal ["2: #{message}"], messages("class A\n  #{method}\nend\n"), method
  end
end

MISSING = "Define the methods `method_missing` answers with `def`, so a search for their names finds them."

def test_a_singleton_method_on_a_local_is_allowed_when_configured
  source = "def build_record(base)\n  record = Record.new\n  record.define_singleton_method(:children) { [] }\n  base.define_singleton_method(:a) { 1 }\n  @record.define_singleton_method(:b) { 2 }\n  record.define_method(:c) { 3 }\nend\n"
  allowed = lambda do |value|
    config = RuboCop::Config.new(
      CopRunner.config.to_h.merge("DynamicMethods/DefineMethod" => CopRunner.config.for_cop("DynamicMethods/DefineMethod").merge("AllowSingletonMethodOnLocal" => value)),
      "(test)"
    )
    team = RuboCop::Cop::Team.mobilize([RuboCop::Cop::DynamicMethods::DefineMethod], config, raise_error: true, stdin: source)
    team.investigate(RuboCop::ProcessedSource.new(source, 3.4, "test.rb")).offenses.map(&:line)
  end
  assert_equal [3, 4, 5, 6], allowed.call(false)
  assert_equal [5, 6], allowed.call(true)
end

  def test_a_class_eval_with_a_block_and_a_plain_def_are_not_offenses
    assert_empty messages("class A\n  class_eval do\n    def a; end\n  end\n\n  def b; end\nend\n")
    assert_empty messages("class A\n  def configure(&block) = instance_eval(&block)\nend\n")
  end

  # A class that defines its own `eval` calls that one, which runs no Ruby.
  def test_a_call_of_the_class_own_eval_is_not_an_offense
    assert_empty messages("class Calc\n  def run(node) = eval(node, {})\n\n  private\n\n  def eval(node, env) = env.fetch(node)\nend\n")
    assert_empty messages("class Calc\n  def self.eval(code) = code\n\n  eval \"def b; end\"\nend\n")
    assert_empty messages("class Calc\n  class << self\n    def class_eval(*) = nil\n  end\n\n  class_eval \"def b; end\"\nend\n")
  end

  # In the class body self is the class, so an instance `def eval` is not the
  # one called there, and neither is a method of a class nested inside.
  def test_a_method_the_call_cannot_reach_does_not_hide_the_offense
    assert_equal ["4: `eval` evaluates a string that defines `b`; define it with `def`, so a search finds it."],
                 messages("class A\n  def eval(node, env) = node\n\n  eval \"def b; :b; end\"\nend\n").map { _1.sub(/ Not autocorrected:.*/, "") }
    assert_equal 1, messages("class Outer\n  class Inner\n    def class_eval(*) = nil\n  end\n\n  class_eval \"def ping; :pong; end\"\nend\n").size
  end
end
