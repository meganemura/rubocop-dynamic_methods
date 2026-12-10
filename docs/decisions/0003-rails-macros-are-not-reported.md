# 3. Rails macros are not reported

## Context

`attribute`, `enum`, `scope`, `alias_attribute`, `has_many`, `store_accessor`, and the other Rails macros define methods that a search for `def name` does not find. In a Rails application they are far more common than `define_method`. A trial on a mid-size Rails application asked whether they should be reported, either by default or by a report-only cop that is off by default, as `DynamicMethods/Delegation` is (decision 2).

Two things set them apart from the calls the department reports:

- The name is written in the declaration, and Rails documents the methods it makes from it. `enum :state, { paid: 1 }` makes `paid?` and `paid!`, so a search for `paid` finds the line. A name `define_method` builds from a loop variable appears nowhere.
- No def can replace one. The macro casts types, builds queries, or tracks changes besides defining a method. A report would give the reader nothing to write. `Delegation` differs here: a project can choose to write its forwarders as defs, and the cop names what each def forwards to.

## Decision

The cops do not report Rails macros, and no cop for them is added. The README says so, with the reason, under "What the cops leave out".

## Consequences

A reader who wonders why `scope :recent` is not reported finds the answer in the README. If a Rails macro turns up whose names a search cannot reach from its declaration, it is a new case to weigh against this record.
