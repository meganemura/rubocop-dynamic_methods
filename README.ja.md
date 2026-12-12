# rubocop-dynamic_methods

Ruby のメタプログラミングで定義されたメソッドを見つける RuboCop の cop です。
`paid?` が `define_method` や文字列 eval で作られていると、`def paid?` を検索しても何も見つかりません。
主な読み手としてコーディングエージェントを想定し、人が読む場合も考慮しています。
この cop はそうしたメソッドを見つけ、通常の `def` による定義に書き換えます。

```ruby
# frozen_string_literal: true

class Order
  STATES = %i[draft paid].freeze

  STATES.each do |state|
    define_method(:"#{state}?") { @state == state }
  end
end
```

```sh
$ rubocop -A --only DynamicMethods order.rb
order.rb:7:5: C: [Corrected] DynamicMethods/DefineMethod: Define draft?, paid? with def, so a search for def name finds them.
```

```ruby
# frozen_string_literal: true

class Order
  STATES = %i[draft paid].freeze

  def draft?
    @state == :draft
  end

  def paid?
    @state == :paid
  end
end
```

## はじめかた

```ruby
# Gemfile
gem "rubocop-dynamic_methods", require: false
```

```yaml
# .rubocop.yml
plugins:
  - rubocop-dynamic_methods
```

RuboCop 1.72 以降と Ruby 3.2 以降で動きます。

## cop の一覧

| cop | 見つけるもの | 自動修正 |
| --- | --- | --- |
| `DynamicMethods/DefineMethod` | `define_method` と `define_singleton_method` | `def name` と `def self.name` に書き直す |
| `DynamicMethods/StringEval` | 文字列を渡した `class_eval`、`module_eval`、`instance_eval`、`eval` | 文字列の中の def に書き直す |
| `DynamicMethods/MethodMissing` | `def method_missing` | しない |
| `DynamicMethods/Delegation`(初期値は無効) | `delegate`、`delegate_missing_to`、`def_delegator`、`def_delegators` | しない |

`DynamicMethods/Delegation` は警告を出すだけです。
委譲はよく使われる書き方で、def にすると同じメソッドにならないからです。
Forwardable は private メソッドも呼べますし、どちらもどんな引数でも受け取ります。
使うときは、`.rubocop.yml` の `DynamicMethods/Delegation` に `Enabled: true` を書きます。

## 同じになるときだけ直す

自動修正は、Ruby が同じメソッドを定義するときだけ def を書きます。
同じとは、名前、引数、本体、公開範囲が同じことです。
確かめられないときは、理由を書いた警告だけを出し、コードはそのままにします。

```ruby
class Feed
  ELEMENTS = %w[title link]
  include Parsing

  ELEMENTS.each do |name|
    class_eval <<~RUBY, __FILE__, __LINE__ + 1
      def #{name}; @values[:#{name}]; end
    RUBY
  end
end
```

```text
feed.rb:6:5: C: DynamicMethods/StringEval: class_eval evaluates a string that defines methods named #{name}; write them with def, so a search finds them. Not autocorrected: ELEMENTS is not frozen, and include Parsing runs between its assignment and the loop.
```

理由は、次に def を書く人やエージェントに向けて書いています。

RuboCop はソースを読むだけで実行しません。
そのため、ソースだけで名前がすべて決まるときにだけ書き直せます。

- 呼び出しがレシーバーなしか `self` で、クラスやモジュールの本体に直接あること。
  `class_eval`、`module_eval`、`class_exec`、`module_exec`、`Class.new`、`Module.new`、`Struct.new`、`Data.define` のブロックも、クラスの本体として扱います。
  そこでの def は、同じモジュールに、同じ公開範囲と定数の探し方で定義されるからです。
  `included do` のような他のメソッドのブロックは扱いません。
  どこに定義されるかは、そのブロックを実行するコードにしか分からないからです。
  または、そこにあるリテラルの Array か Hash に対する `each` の中にあること。
  そこにある `if` や `unless` の枝の中も同じに扱い、def は枝の中に書きます。
  `private`、`protected`、`public`、`module_function` のただ一つの引数も同じに扱います。
  `private define_method(:a) { }` は `private def a` になります。
  定数は、同じ本体の中でループより前に一度だけ、リテラルの Array か Hash を入れていればリテラルとして扱います。
  `LIST.keys` と `LIST.values` も同じです。
  freeze していないリストでは、代入からループまでの間に、def、リテラルの定数、`attr_reader :a` のような呼び出ししか置けません。
  そうすれば、間でリストが変わることはないからです。
  `Base::NAMES` のような他のモジュールの定数は書き直しません。
  別のファイルで変えられるからです。
- `def self.delegate_to_metadata(key)` のようにメソッドを定義するクラスメソッドは、同じクラスの本体でリテラルを渡して呼んでいる場所に展開します。
  `delegate_to_metadata :file_path` は `def file_path` になります。
  クラスメソッドそのものは、他から呼ばれるかもしれないので残します。
  引数なしの `private` のあとの呼び出しは書き直しません。
  他のメソッドの中で定義したメソッドは public になるからです。
- そのループの中の他の呼び出し(`alias_method`、`attr_reader`、`private`、`ruby2_keywords` など)は、値ごとに、前の def のあとへ写します。
  ループ変数から作った名前は、`alias_method :refute_text, :assert_text` のように Symbol にします。
  ループがローカル変数に代入するとき、引数なしの `private` を呼ぶとき、`next`、`break`、`return` を使うときは書き直しません。
  ブロックとクラスの本体では、これらの意味が違うからです。
- ループの値をリテラルに置き換えるのは、読むたびに同じオブジェクトになるときだけです。
  Symbol、小さい Integer、nil、true、false、そして `# frozen_string_literal: true` のもとでの String です。
- ブロックが外側のローカル変数を共有しているときは書き直しません。
  def では意味が変わるものを使っているときも書き直しません。
  番号付きパラメーター、`it`、`yield`、`binding`、`local_variables`、`block_given?`、`eval`、引数なしの `super`、ループの外の `break` と `redo` です。
  メソッドを抜ける `next` は `return` に書き直します。
- 引数なしの `private`、`protected`、`module_function` のあとにある文字列 eval は書き直しません。
  文字列 eval で作った def は、そこでも public になるからです。
  文字列に def 以外のものがあるときも書き直しません。
  文字列の中のコードに文字列リテラルがあり、ファイルの `# frozen_string_literal:` で freeze するかどうかが変わるときも書き直しません。
  このマジックコメントは、文字列 eval でコンパイルするコードには効かないからです。
  文字列の中で、コードの横にある埋め込みのないコメント(`def #{name}` の横の `# def hour` など)は、展開の一例を示すものなので、def には写しません。
  コードのない行に単独で書いたコメントは、埋め込みがあってもなくても残します。
  コードの横にあるディレクティブ(`# :nodoc:` や `# rubocop:disable` など)も残します。
  文字列とリテラルのファイル名と行番号(`__FILE__, __LINE__ + 1` など)のほかに引数を渡しているときも書き直しません。
  def にすると、その引数のコードが実行されなくなるからです。

自動修正は RuboCop でいう unsafe です。
`define_method`、`class_eval`、`Array#each` が Ruby 本来のものだと仮定しているからです。
`rubocop -A` で実行してください。

決まりの全体は [docs/decisions/0001-exact-or-refused.md](docs/decisions/0001-exact-or-refused.md) にあります。

## def を書けないとき

理由によっては、このファイルの中では def を書けません。
名前やモジュールが、コードを実行して初めて決まるからです。

- `its name comes from ...`: 名前が引数などの値です。
- `it defines the method on ...` と `it evaluates the string on ...`: メソッドが別のオブジェクトに定義されます。
- `it runs inside the method ...`: 名前を知っているのは呼び出し側だけです。
- `... which is not a literal list`: ループが、コードで計算した値を回っています。

こうしたコードは、多くの場合そのままで正しいものです。
たとえば、呼び出し側が名前を決めたメソッドを包むモジュールです。

```text
tracing.rb:5:7: C: DynamicMethods/DefineMethod: Define this method with def, so a search for its name finds it. Not autocorrected: its name comes from name.
```

理由をコメントに書き、その行で cop を無効にします。
次に読む人は、警告ではなくその判断を目にします。

```ruby
module Tracing
  def self.wrap(klass, name)
    klass.prepend(Module.new do
      # The caller names the method, so no def can be written here.
      define_method(name) do |*args, &block| # rubocop:disable DynamicMethods/DefineMethod
        Trace.record(name) { super(*args, &block) }
      end
    end)
  end
end
```

ファイルごと外すときは、`.rubocop.yml` でその cop の `Exclude` に並べます。

### 1 つのオブジェクトのメソッドを差し替えるとき

テストやプレビューでは、1 つのオブジェクトだけのメソッドを差し替えることがあります。

```ruby
def build_record
  record = Record.new(name: "a")
  record.define_singleton_method(:children) { [] }
  record
end
```

これは def にできません。
差し替えられる元のメソッドには自分の def があるので、検索でも見つかります。
`AllowSingletonMethodOnLocal: true` にすると、ローカル変数や引数に対する `define_singleton_method` を報告しなくなります。

```yaml
DynamicMethods/DefineMethod:
  AllowSingletonMethodOnLocal: true
```

初期値は無効です。
アプリのコードで同じ呼び出しをすると、検索で見つからないメソッドが増えるからです。
アプリのコードでは報告し、テストでは黙らせたいときは、代わりにテストのディレクトリを外します。

```yaml
DynamicMethods/DefineMethod:
  Exclude:
    - "spec/**/*"
    - "test/**/*"
```

### Hash を引く `method_missing`

属性を Hash から `method_missing` で返すクラスは、引いている Hash の名前とともに報告されます。

```ruby
class Attributes
  def initialize(**values) = @values = values

  def method_missing(name, *) = @values.fetch(name)

  def respond_to_missing?(name, include_private = false) = @values.key?(name) || super
end
```

```text
attributes.rb:4:7: C: DynamicMethods/MethodMissing: Define the methods method_missing answers with def, so a search for their names finds them. It looks the name up in @values: when its keys are known, list them with Struct, Data.define, or attr_reader.
```

たとえば `@values[name.to_s.gsub(/_([a-z])/) { $1.upcase }]` のように、`placed_at` というメソッド名を `placedAt` に変換してキーにする場合も検出します。
キーが決まっているなら、`Data.define(:name, :email)` や `attr_reader :name, :email` で、それぞれに検索で見つかる名前を付けられます。
cop はこれを書き直しません。
キーを知っているのは、Hash に値を入れるコードだけだからです。

### 直らない警告にも付く `[Unsafe Correctable]`

`rubocop --format offenses` は、`DynamicMethods/DefineMethod` と `DynamicMethods/StringEval` の横に `[Unsafe Correctable]` と出します。
`Not autocorrected:` で終わる警告も、その cop の数に含まれます。
この formatter は、警告ごとではなく cop ごとに印を付けるからです。
標準の formatter は、`rubocop -A` で直る警告だけに `[Correctable]` を付け、最後の行でその数を数えます。

```text
1 file inspected, 2 offenses detected, 1 offense autocorrectable
```

## 対象にしないもの

`attribute`、`enum`、`scope`、`alias_attribute`、`has_many`、`store_accessor` といった Rails のマクロもメソッドを定義しますが、報告しません。
どれもクラスの中の宣言でメソッドの名前を書き、Rails はその名前から作るメソッド名を決まりとして説明しています。
たとえば `enum :state, { paid: 1 }` は `paid?` と `paid!` を作るので、`paid` で検索すればその行が見つかります。
こうしたマクロは def に置き換えられません。
型の変換やクエリ作りなど、メソッドを定義する以上のことをするからです。
報告すると、ほとんどのモデルで正しいコードに警告が並び、読み手が cop を無視するようになります。

## 書き直しの確かめ方

`test/hegel/rewrite_test.rb` は hegeltest でクラスを作り、cop で直し、元のクラスと直したクラスを両方読み込みます。
そして Ruby が答える内容を比べます。
公開範囲ごとのメソッド名、引数、戻り値、呼び出しで設定されるインスタンス変数です。

## ライセンス

MIT です。
[LICENSE](LICENSE) を見てください。
