# Changelog

## [Unreleased]

- The gem needs Ruby 3.4 or later. Ruby 3.2 and 3.3 are no longer supported.
- `MethodMissing` keeps the Hash hint for direct calls with simple literal arguments when the closure still looks up the method name. It skips calls with the wrong number of arguments for a lambda.

- `MethodMissing` checks the name at the call site when a lambda or proc looks it up in a Hash. It omits the Hash hint if it cannot trace the closure to a direct call.

- `MethodMissing` keeps the Hash hint when a local holds a lambda or proc that would replace the name, but the code does not read that local until after the lookup statement.

- `MethodMissing` skips the Hash hint after a reassignment such as `name = :fixed`. A conversion such as `name = name.to_s` keeps the hint.

- `MethodMissing` names the Hash when `sub` or `gsub` converts the method name to a key. It skips lookups that use a nested method's parameter or a block parameter of the same name.

- The gem declares the RuboCop, parser and lint_roller type names used by its RBS so a consumer can load the signatures without development stubs.

- A `define_method`, a string eval, a loop, or a class method that sits in the superclass of a class or after `class <<`, such as `class A < define_method(:a) { 1 }`, is refused with the reason that it is not called directly in a class or module body. That code runs before the body opens, with the self around the class, and the autocorrection used to write `class A < def a`, which defines `a` as a private method of Object instead of a public one.

## [0.2.0] - 2026-12-10

- The gem ships RBS signatures for its classes in `sig/`.
- A `define_method` in a loop that sits further left than the loop is refused with the reason that it is not indented under the loop. It used to stop the cop with an error, and the offense was lost.
- A string eval whose file or line argument is anything but a literal, such as `class_eval "def ping; end", note("audit.rb")`, is refused with that argument named. The autocorrection used to write the defs and drop the argument, so the code in it no longer ran.
- `define_method(:a, &)` says that the body is the block given to the method around it (`&`). The reason used to name the block with empty backticks.
- A string eval that interpolates a variable without braces, such as `class_eval "def #@name; end"`, is reported with the names it defines. It used to stop `DynamicMethods/StringEval` with an error, and the offense was lost.
- A loop that is not written out names what holds it: the method it runs in, the loop around it, or the block such as `included do`. It used to say only that the loop is not directly in a class or module body.
- A string eval that is written out leaves out each comment beside the code that holds no interpolation, such as `# def hour` beside `def #{name}`. Such a comment shows one expansion of the string, and copied onto every def it put `# def hour` beside `def min`. Dropping it was chosen over refusing the rewrite: a refusal leaves no `def min` for a search to find, while the defs without the comment are each found by their own name. A comment on a line of its own stays, and so does a directive beside code (`:nodoc:`, `rubocop:`, `steep:`), which speaks to RDoc or a checker about that line on every def. `bin/check-corpus` now fails when a def carries a `# def name` comment for another name.
- `DynamicMethods/StringEval` skips a call with no receiver when the class or module around it defines a method of that name that self answers to there: a method such as a private `def eval(node, env)` for a call in another method, and a `def self.eval` or a def in `class << self` for a call in the class body. A def in a nested class does not count. A receiverless `eval` or `instance_eval` that is reported no longer says it runs on another receiver: `eval` says that the rewrite writes out only `class_eval` and `module_eval`, and `instance_eval` says that its defs are singleton methods.
- `private define_method(:secret) { 1 }`, and the same with `protected`, `public`, or `module_function`, is autocorrected to `private def secret`. It used to be refused with the reason that it is not called directly in a class or module body. In a loop it is still refused, and the reason says that the loop passes `define_method` to `private`.
- `bin/check-corpus` prints the error of a RuboCop or Bundler run that fails, and exits 1. It used to hide that error and stop with `JSON::ParserError`.
- The README says which reasons mean that no def can be written in the file, and how to mark such code: a comment with the reason and `# rubocop:disable` on that line, or `Exclude` in `.rubocop.yml`.
- `DynamicMethods/DefineMethod` takes `AllowSingletonMethodOnLocal`. Set to `true`, it does not report `define_singleton_method` on a local variable or a parameter, which is how a test or a preview replaces a method on one object. It is `false` by default.
- `DynamicMethods/MethodMissing` names the Hash a `method_missing` looks the name up in, such as `@values` in `@values.fetch(name)`, and says that `Struct`, `Data.define`, or `attr_reader` can list its keys when they are known.
- The README says that `--format offenses` marks a whole cop `[Unsafe Correctable]`, including offenses that end in `Not autocorrected:`, and which output counts the offenses `rubocop -A` corrects.
- The README and `docs/decisions/0003-rails-macros-are-not-reported.md` say why Rails macros such as `scope`, `enum`, and `attribute` are not reported.

## [0.1.0] - 2026-11-13

First release. rubocop-dynamic_methods finds methods that Ruby metaprogramming defines and writes them as plain `def`s, so a search for `def name` finds them.

- `DynamicMethods/DefineMethod` reports `define_method` and `define_singleton_method`, and autocorrects them to `def name` and `def self.name`.
- `DynamicMethods/StringEval` reports `class_eval`, `module_eval`, `instance_eval`, and `eval` with a string, and autocorrects a `class_eval` or `module_eval` string that holds only defs to those defs.
- `DynamicMethods/MethodMissing` reports `def method_missing`.
- `DynamicMethods/Delegation`, disabled by default, reports `delegate`, `delegate_missing_to`, `def_delegator`, and `def_delegators` with the names they define. It does not autocorrect, because a def is not the same method.
- The autocorrection runs only when the defs are the same methods: a call directly in a class or module body, or in an `each` over a literal Array, a literal Hash, a constant set once to one of those before the loop, or the `keys` or `values` of such a Hash. An unfrozen constant counts only when no code between its assignment and the loop can change it. Otherwise the offense ends with `Not autocorrected:` and the reason.
- A call in a branch of an `if` or `unless` in a class body is rewritten in that branch. An `if` that calls a bare `private` is refused with that reason.
- The autocorrection is unsafe: it trusts that `define_method`, `class_eval`, and `Array#each` are Ruby's own.
- A block of `class_eval`, `module_eval`, `class_exec`, `module_exec`, `Class.new`, `Module.new`, `Struct.new`, or `Data.define` counts as a class body. A block of any other method, such as `included do`, is refused with that reason.
- A string eval whose code holds a string literal is not autocorrected when the file's `# frozen_string_literal:` setting differs from the code's own, because the literal would change between mutable and frozen.
- A loop that also calls `alias_method`, `attr_*`, `private name`, `ruby2_keywords`, or other methods with the loop variable is unrolled: each call is copied once per value, and a name built from the loop variable becomes a Symbol. A loop that assigns a local, calls a bare `private`, or uses `next`, `break`, or `return` is refused with that reason.
- A class method that defines methods (`def self.record(name)` with `define_method(name)` in it) is written out at each call in the same class body that gives it literal arguments, so `record :and_return` becomes `def and_return`. The class method stays. A define_method inside any other method says that only the method's callers know which names it defines.
- A string eval that is not rewritten says what it evaluates: the defs a literal string holds, the def names an interpolated string makes (such as `#{name}?`), or the code it comes from. `instance_eval(&block)` is not reported, since it runs a block.
- A `define_method` whose body is not a literal block says what the body is: a copy of a named method such as `Kernel#send`, a block passed in from the caller, `&:name`, or a lambda.
- `bin/check-corpus ROOT` checks the autocorrection on a folder of unpacked gems without loading them.
- A lint_roller plugin, for RuboCop 1.72 or later, on Ruby 3.2 or later.
