# Telemetry Policy Specification

**Status:** Development

**Protobuf:**
[`opentelemetry/proto/policies/v1development`](../../opentelemetry/proto/policies/v1development)

<details>
<summary>Table of Contents</summary>

<!-- START doctoc -->

- [Abstract](#abstract)
- [Overview](#overview)
- [Design Principles](#design-principles)
- [Policy Structure](#policy-structure)
- [Matching](#matching)
  * [Field Selection](#field-selection)
  * [AttributePath](#attributepath)
  * [Predicates](#predicates)
    + [**`exists`**](#exists)
    + [**`glob`**](#glob)
    + [**`contains`**](#contains)
    + [**`regex`**](#regex)
  * [Typed Values](#typed-values)
  * [Identifier Fields](#identifier-fields)
  * [Negation](#negation)
- [Log Filter Policy](#log-filter-policy)
  * [Log Selectors](#log-selectors)
- [Log Transform Policy](#log-transform-policy)
  * [Execution Order](#execution-order)
  * [Mutation Selectors](#mutation-selectors)
  * [Rename](#rename)
  * [Add](#add)
  * [Remove](#remove)
  * [Redact](#redact)
- [Metric Filter Policy](#metric-filter-policy)
  * [Granularity](#granularity)
  * [Metric Selectors](#metric-selectors)
- [Span Sampling Policy](#span-sampling-policy)
  * [Span Selectors](#span-selectors)
  * [Sampling Modes](#sampling-modes)
  * [Tracestate Handling](#tracestate-handling)
- [Evaluation Model](#evaluation-model)
  * [Stages](#stages)
  * [Precedence](#precedence)
  * [Match Outcome Semantics](#match-outcome-semantics)
- [Validation and Error Handling](#validation-and-error-handling)
  * [Parse Errors](#parse-errors)
  * [Compilation Errors](#compilation-errors)
  * [Runtime Errors](#runtime-errors)
- [YAML Representation](#yaml-representation)
- [Conformance](#conformance)
- [Implementation Notes](#implementation-notes)
  * [Choosing a Regular Expression Engine](#choosing-a-regular-expression-engine)
  * [Identifier Comparison](#identifier-comparison)
- [Design Decisions and Tradeoffs](#design-decisions-and-tradeoffs)
  * [One atomic policy type per intent](#one-atomic-policy-type-per-intent)
  * [The `Policy` envelope is mandatory](#the-policy-envelope-is-mandatory)
  * [A typed action, not a polymorphic keep string](#a-typed-action-not-a-polymorphic-keep-string)
  * [Keep overrides drop, most restrictive within sampling](#keep-overrides-drop-most-restrictive-within-sampling)
  * [Initial trace policy: span sampling](#initial-trace-policy-span-sampling)
  * [One shared predicate message](#one-shared-predicate-message)
  * [The target is a message, not an inline oneof](#the-target-is-a-message-not-an-inline-oneof)
  * [The target never carries the expected value](#the-target-never-carries-the-expected-value)
  * [`exists` is `google.protobuf.Empty`](#exists-is-googleprotobufempty)
  * [A small predicate set](#a-small-predicate-set)
  * [Required `glob` and recommended (optional) `regex` (RE2)](#required-glob-and-recommended-optional-regex-re2)
  * [`regex` is an unanchored partial match](#regex-is-an-unanchored-partial-match)
  * [Identifier fields are matched as hexadecimal text](#identifier-fields-are-matched-as-hexadecimal-text)
  * [`contains` is typed and covers arrays](#contains-is-typed-and-covers-arrays)
  * [An attribute path](#an-attribute-path)
  * [Metric granularity follows the matchers](#metric-granularity-follows-the-matchers)
  * [Scope fields are shared, resource schema URL is removed](#scope-fields-are-shared-resource-schema-url-is-removed)
  * [Log sampling and rate limiting are deferred](#log-sampling-and-rate-limiting-are-deferred)
  * [A transform inserts a typed value](#a-transform-inserts-a-typed-value)
  * [Immutable correlation IDs and compile-time transform target validation](#immutable-correlation-ids-and-compile-time-transform-target-validation)
  * [The transport is out of scope](#the-transport-is-out-of-scope)
- [Deferred Features](#deferred-features)
- [References](#references)

<!-- END doctoc -->

</details>

The key words "MUST", "MUST NOT", "REQUIRED", "SHALL", "SHALL NOT", "SHOULD",
"SHOULD NOT", "RECOMMENDED", "MAY", and "OPTIONAL" in this document are to be
interpreted as described in [RFC 2119](https://www.rfc-editor.org/rfc/rfc2119).

## Abstract

This document specifies the structure and the semantics of a telemetry policy. A
policy is an atomic, portable rule that keeps, drops, samples, or modifies
telemetry. Policies reference the OpenTelemetry data model, so one policy runs
unchanged in an SDK, in a Collector, or in any other component that implements
this specification.

## Overview

A policy declares one intent: match specific telemetry, then apply one action. A
policy is an independent unit. A policy MUST NOT reference another policy, and a
policy MUST NOT depend on its position in a list. This independence lets a
consumer evaluate a large policy set in parallel without coordination.

This document defines four standard policy types:

| Policy               | Signal  | Effect                                 |
| -------------------- | ------- | -------------------------------------- |
| `LogFilterPolicy`    | Logs    | Keeps or drops a log record.           |
| `LogTransformPolicy` | Logs    | Modifies a surviving log record.       |
| `MetricFilterPolicy` | Metrics | Keeps or drops a metric or data point. |
| `SpanSamplingPolicy` | Traces  | Samples a span by probability.         |

In addition, the `Policy` envelope includes a `custom_policy`
(`google.protobuf.Any`) extension point so implementations and distributions can
define custom or experimental policy types without modifying the base schema.

## Design Principles

This specification follows the
[OpenTelemetry Specification Principles](https://opentelemetry.io/docs/specs/otel/specification-principles/),
with these additional constraints:

- **Atomic.** One policy carries one matcher list and one action.
- **Self-contained.** A policy MUST NOT reference another policy.
- **Commutative.** The order of a policy set MUST NOT change the outcome of a
  filter decision or a sampling decision.
- **Fail-open.** An invalid, malformed, or failing policy MUST NOT cause
  telemetry loss.
- **Safe by default.** Telemetry that no policy matches passes through
  unchanged.
- **Uniform.** The predicate set, the value types, and the path syntax are
  identical across every signal.

## Policy Structure

Every policy MUST be wrapped in the `Policy` envelope, which supplies a unique
identifier, lifecycle state, and operator metadata across all transports:

| Field         | Type          | Default | Description                                                    |
| ------------- | ------------- | ------- | -------------------------------------------------------------- |
| `id`          | string        | -       | REQUIRED. Unique within its scope.                             |
| `name`        | string        | empty   | A short name for an operator to read.                          |
| `description` | string        | empty   | The purpose of the policy.                                     |
| `enabled`     | optional bool | `true`  | Whether a consumer evaluates the policy.                       |
| `labels`      | `KeyValue[]`  | empty   | Operator metadata. Not interpreted.                            |
| `definition`  | oneof         | -       | REQUIRED. Exactly one standard policy type or `custom_policy`. |

`custom_policy` (`google.protobuf.Any`, field `100`) carries a custom or
experimental policy payload whose `type_url` (`@type` in Protobuf JSON and
YAML) uniquely identifies the policy schema.

A consumer MUST treat a policy with `enabled` set to `false` as absent. Such a
policy MUST NOT match, keep, drop, sample, or transform any telemetry.

`PolicySet` carries a complete set of policies. A consumer that receives a new
`PolicySet` MUST replace its whole set.

## Matching

The policy types defined here carry a `matches` list. A consumer combines the
matchers with AND: every matcher MUST report true before the policy applies.

A filter policy (`LogFilterPolicy`, `MetricFilterPolicy`) MUST carry at least
one matcher; a consumer MUST reject a filter policy with an empty `matches`
list so that a filter policy cannot drop or keep every record by accident. On
`LogTransformPolicy` and `SpanSamplingPolicy`, `matches` MAY be empty, in
which case the policy matches every log record or span.

A matcher has three parts:

| Part        | Description                                           |
| ----------- | ----------------------------------------------------- |
| `target`    | REQUIRED. What to inspect.                            |
| `predicate` | REQUIRED. How to compare the value that target reads. |
| `negate`    | OPTIONAL. Inverts the result. Defaults to `false`.    |

The target says **what to read**. The predicate says **how to compare it**. A
target never carries an expected value, and a predicate never names a field:

```yaml
# Read the span kind, then compare it to "SERVER".
- target: { record_field: SPAN_RECORD_FIELD_KIND }
  predicate: { equals: { string_value: SERVER } }
```

Because the value lives in the predicate, every predicate works against every
target. The same `SPAN_RECORD_FIELD_NAME` target accepts an exact match or a
wildcard comparison without a schema change:

```yaml
# Match any v1 API span name.
- target: { record_field: SPAN_RECORD_FIELD_NAME }
  predicate: { glob: "GET /api/v1/*" }
```

A design that put the value in the target, such as `span_kind: SERVER`, would
force a dummy predicate and could never express the second matcher.

Every signal shares one predicate set, so a matcher differs between signals only
in its target. These three matchers read a log record, a metric data point, and
a span, and the predicate is identical in all three:

```yaml
- target: { log_attribute: { path: ["http.response.status_code"] } }
  predicate: { gte: { int_value: 500 } }
- target: { datapoint_attribute: { path: ["http.response.status_code"] } }
  predicate: { gte: { int_value: 500 } }
- target: { span_attribute: { path: ["http.response.status_code"] } }
  predicate: { gte: { int_value: 500 } }
```

### Field Selection

A selector MUST set exactly one variant.

Every signal offers these four variants:

| Variant              | Type            | Description                         |
| -------------------- | --------------- | ----------------------------------- |
| `resource_attribute` | `AttributePath` | A resource attribute.               |
| `scope_attribute`    | `AttributePath` | An instrumentation scope attribute. |
| `scope_field`        | `ScopeField`    | A first-class scope field.          |
| `<signal>_attribute` | `AttributePath` | The signal's own attributes.        |

`ScopeField` holds `SCOPE_FIELD_NAME`, `SCOPE_FIELD_VERSION`, and
`SCOPE_FIELD_SCHEMA_URL`.

Each signal adds its own first-class field enum and, where it applies, extra
variants. See the section for that signal.

### AttributePath

An `AttributePath` locates an attribute or structured body field by a sequence
of map keys.

- One segment selects a top-level key: `["http.route"]`.
- Several segments traverse nested maps (`KeyValueList`):
  `["http", "request", "method"]`.
- Every segment is treated as a map key (if an intermediate value along the
  path is not a `KeyValueList` map, the target is treated as absent).
- An empty path, or a path containing an empty segment (`""`), is invalid.

The protobuf wraps the list in an `AttributePath` message:

```yaml
log_attribute:
  path: ["http", "method"]
```

### Predicates

A matcher MUST set exactly one predicate.

| Predicate  | Argument       | Implementation Support | Matches when                                          |
| ---------- | -------------- | ---------------------- | ----------------------------------------------------- |
| `exists`   | `Empty`        | REQUIRED               | The target is present.                                |
| `equals`   | `ScalarValue`  | REQUIRED               | The target value equals the scalar.                   |
| `glob`     | string         | REQUIRED               | The target string value satisfies the glob pattern.   |
| `gt`       | `NumericValue` | REQUIRED               | The target number is greater than the argument.       |
| `gte`      | `NumericValue` | REQUIRED               | The target number is greater than or equal to it.     |
| `lt`       | `NumericValue` | REQUIRED               | The target number is less than the argument.          |
| `lte`      | `NumericValue` | REQUIRED               | The target number is less than or equal to it.        |
| `contains` | `ScalarValue`  | REQUIRED               | The target value holds the scalar. See below.         |
| `regex`    | string         | RECOMMENDED (OPTIONAL) | The target string value satisfies the RE2 expression. |

#### **`exists`**

For an attribute, the target is present when the key exists. For a first-class
field that carries no presence information in the OpenTelemetry data model, the
target is present when the field holds a non-default value, except where a field
states otherwise (for example, `METRIC_DESCRIPTOR_FIELD_IS_MONOTONIC` is present
for every Sum whether `true` or `false`, and `SPAN_RECORD_FIELD_KIND` is always
present). To test for absence, pair `exists` with `negate: true`.

#### **`glob`**

`glob` matches when the target string value satisfies the wildcard pattern.
Matching is a case-sensitive full-string match where:

- `*` matches any number of characters, including none.
- `?` matches any single character.
- Every other character matches only itself.

The predicate applies only to a string target value. This matches the wildcard
syntax used by `IncludeExclude` in
[OpenTelemetry Declarative Configuration](https://github.com/open-telemetry/opentelemetry-configuration/blob/main/schema/common.yaml).

#### **`contains`**

The meaning follows the type of the target value:

- An array value matches when any element equals the scalar.
- A string value matches when it holds `string_value` as a substring.
- A bytes value matches when it holds `bytes_value` as a subsequence.

#### **`regex`**

Implementation support for `regex` is **RECOMMENDED** (`SHOULD`), though
**OPTIONAL** for conformance. A consumer that does not support `regex` MUST
reject any policy that uses it as a [compilation error](#compilation-errors)
(keeping the entire policy inert) and MUST NOT ignore the matcher.

When a consumer supports `regex`, it MUST use
[RE2 syntax](https://github.com/google/re2/wiki/Syntax). The expression is an
**unanchored partial match**, as Go `regexp.MatchString` and OTTL `IsMatch`
define it. To require a full match, supply the anchors `^` and `$`. To match
without regard to case, supply the flag `(?i)`. The predicate applies only to a
string target value.

Without the flag `(?m)`, `^` matches only at the start of the target value, and
`$` matches only at its end. `$` MUST NOT match before a trailing newline. This
rule is normative because the PCRE family and the RE2 family disagree on it by
default: `^ERROR$` MUST reject the value `"ERROR\n"`.

A consumer MUST reject a pattern that RE2 syntax does not accept, such as a
backreference or a lookaround assertion. This rule keeps a policy portable, and
it keeps evaluation linear in the length of the target value, so a policy author
cannot push an expression that exhausts the consumer.

The engine is not fixed. A consumer that supports `regex` MAY use any regular
expression engine whose accepted language covers RE2 syntax and whose results
agree with the rules above. See [Implementation Notes](#implementation-notes).

**Type mismatch.** A predicate MUST NOT raise an error. A target value of the
wrong type simply does not match. A consumer MUST NOT drop or modify telemetry
because of a type mismatch.

### Typed Values

`ScalarValue` holds one scalar. `NumericValue` holds one number.

```
ScalarValue {
  // exactly one of:
  string_value: string
  int_value:    int64
  bool_value:   bool
  double_value: double
  bytes_value:  bytes
}

NumericValue {
  // exactly one of:
  int_value:    int64
  double_value: double
}
```

`equals` matches when the target value has the same type and the same value as
the argument. An integer and a double are compared in one numeric domain by
exact mathematical value, so across `equals`, `contains`, `gt`, `gte`, `lt`, and
`lte`, an `int_value` argument MUST be compared against a `double` target (and a
`double_value` argument against an `int64` target) without losing 64-bit integer
precision (for example, `int64(2^53 + 1)` MUST NOT match `double(2^53)`). A
`double_value` in a policy MUST be finite (`NaN`, `+Inf`, and `-Inf` are
compilation errors); at runtime, any comparison against a `NaN` target value
evaluates to `false` (before `negate`). Every other pairing of types does not
match.

Examples:

```yaml
- target: { log_attribute: { path: ["http.response.status_code"] } }
  predicate: { gte: { int_value: 500 } }
- target: { log_attribute: { path: ["sampling.ratio"] } }
  predicate: { lt: { double_value: 0.5 } }
- target: { log_attribute: { path: ["cache.hit"] } }
  predicate: { equals: { bool_value: true } }
- target: { resource_attribute: { path: ["service.name"] } }
  predicate: { equals: { string_value: checkout-api } }
```

### Identifier Fields

A trace id, a span id, and a parent span id are byte sequences in the
OpenTelemetry data model. When present, every predicate reads them as their
**canonical lowercase hexadecimal text**: 32 characters for a trace id, 16
characters for a span id and a parent span id. This is how an identifier appears
in the W3C `traceparent` header and throughout OpenTelemetry. An empty or
all-zero byte sequence (16 zero bytes for a trace id, 8 zero bytes for a span id
or a parent span id) MUST be treated as absent: the `exists` predicate evaluates
to `false`, and a string predicate reads the empty text `""`.

An author therefore writes `equals` with a `string_value`:

```yaml
- target: { record_field: SPAN_RECORD_FIELD_TRACE_ID }
  predicate: { equals: { string_value: "4bf92f3577b34da6a3ce929d0e0e4736" } }
```

A consumer SHOULD decode the literal to raw bytes once, when it compiles the
policy, and then compare raw bytes at evaluation time. The text form is the
authoring contract, not a required runtime representation.

`bytes_value` exists for an attribute that carries raw bytes whose type the
selector does not reveal.

### Negation

When `negate` is `true`, the consumer inverts the result of the predicate. A
matcher that would match does not match, and the reverse.

## Log Filter Policy

`LogFilterPolicy` keeps or drops a log record. A consumer evaluates each log
record on its own.

```
LogFilterPolicy {
  matches: LogMatcher[]  // REQUIRED, at least one
  action:  Action        // REQUIRED, ACTION_KEEP or ACTION_DROP
}
```

A policy with an unset action, or with `ACTION_UNSPECIFIED`, is invalid.

### Log Selectors

`LogFieldSelector` (used by `LogMatcher`) selects any field or attribute in
scope for a log record:

| Variant              | Type             | Description                                                 |
| -------------------- | ---------------- | ----------------------------------------------------------- |
| `record_field`       | `LogRecordField` | A first-class field of the log record.                      |
| `log_attribute`      | `AttributePath`  | A log record attribute.                                     |
| `resource_attribute` | `AttributePath`  | A resource attribute.                                       |
| `scope_attribute`    | `AttributePath`  | An instrumentation scope attribute.                         |
| `scope_field`        | `ScopeField`     | A first-class field of the instrumentation scope.           |
| `body_field`         | `AttributePath`  | A nested field inside a structured (`KeyValueList`) `body`. |

When `body_field` is selected and `LogRecord.body` is not a `KeyValueList` map
(or the path does not resolve inside it), the target is treated as absent.

`LogRecordField` values:

| Value                              | Read as                                                          |
| ---------------------------------- | ---------------------------------------------------------------- |
| `LOG_RECORD_FIELD_BODY`            | The body.                                                        |
| `LOG_RECORD_FIELD_SEVERITY_TEXT`   | Text, for example `"INFO"`.                                      |
| `LOG_RECORD_FIELD_SEVERITY_NUMBER` | A number from 1 to 24.                                           |
| `LOG_RECORD_FIELD_TRACE_ID`        | 32-character lowercase hexadecimal text.                         |
| `LOG_RECORD_FIELD_SPAN_ID`         | 16-character lowercase hexadecimal text.                         |
| `LOG_RECORD_FIELD_EVENT_NAME`      | The event name.                                                  |

`SEVERITY_NUMBER_UNSPECIFIED` (`0`) MUST be treated as absent for all
predicates (not just `exists`), so numeric comparisons such as `lt: 9` evaluate
to `false` on log records with no severity set. To match records without a
severity number, pair `exists` with `negate: true`.

## Log Transform Policy

`LogTransformPolicy` modifies a log record that survives the filter stage.

```
LogTransformPolicy {
  matches: LogMatcher[]  // OPTIONAL; if empty, matches all log records
  rename:  LogRename[]   // OPTIONAL
  add:     LogAdd[]      // OPTIONAL
  remove:  LogRemove[]   // OPTIONAL
  redact:  LogRedact[]   // OPTIONAL
}
```

A policy MUST carry at least one operation.

### Execution Order

A consumer MUST apply the operations in this order and MUST NOT reorder them:

1. **Rename.** Change the field key.
2. **Add.** Insert the field.
3. **Remove.** Delete the field.
4. **Redact.** Mask the field value.

A consumer MUST evaluate every `LogTransformPolicy`'s `matches` once against the
pre-transform log record before Stage 1 (`rename`) runs, so mutations from one
policy do not affect which other transform policies match. Within each of the
four operation stages, operations across all matching `LogTransformPolicy` rules
MUST execute in ascending lexicographical (UTF-8 byte) order of `Policy.id`, and
in list order within each policy.

### Mutation Selectors

- `LogTargetSelector` (used by `LogAdd` and `LogRedact`) selects a writable
  `record_field`, `log_attribute`, or `body_field`.
- `LogAttributeSelector` (used by `LogRename.from`, `LogRename.to`, and
  `LogRemove.target`) selects `log_attribute` or `body_field`.

When a write operation (`LogRename.to` or `LogAdd.target`) targets a
multi-segment `log_attribute` or `body_field` path:

- Missing intermediate segments are created as `KeyValueList` maps (if
  `body_field` is targeted and `LogRecord.body` is absent, i.e. empty `AnyValue`
  or `""`, `body` is initialized as a `KeyValueList` map).
- If an existing intermediate value along the path (or `LogRecord.body` itself
  when targeting `body_field`) is not a `KeyValueList` map, the operation yields
  no change (fail-open).

### Rename

```
LogRename {
  from:   LogAttributeSelector  // REQUIRED
  to:     LogAttributeSelector  // REQUIRED
  upsert: bool                  // OPTIONAL, defaults to false
}
```

A source that is absent yields no change. When `from` and `to` resolve to the
same target, the operation yields no change. When `from` and `to` share the same
root (`log_attribute` or `body_field`) and one path is a strict prefix
(ancestor) of the other (for example `["a"]` and `["a", "b"]`), the operation is
invalid and MUST be rejected as a [compilation error](#compilation-errors). When
`upsert` is `false` and the destination already holds a value, the operation
yields no change and the source entry is preserved. When `upsert` is `true`, the
consumer moves the value from `from` to `to`, overwriting any existing value at
`to` and removing the source entry at `from`.

### Add

```
LogAdd {
  target: LogTargetSelector  // REQUIRED
  // source (REQUIRED, exactly one of):
  value:  ScalarValue        // literal scalar value
  upsert: bool               // OPTIONAL, defaults to false
}
```

`LogAdd` wraps `value` in a `source` oneof so future value sources (such as
copying from another field) can be added as new variants without breaking
generated code. An operation with an unset `source` oneof is invalid.

When `upsert` is `false` and the target already holds a value, the operation
yields no change. For first-class `record_field` targets, default empty values
(empty `AnyValue` or `""` for `LOG_RECORD_FIELD_BODY`, `""` for
`LOG_RECORD_FIELD_SEVERITY_TEXT` and `LOG_RECORD_FIELD_EVENT_NAME`, and `0` for
`LOG_RECORD_FIELD_SEVERITY_NUMBER`) are treated as absent. When `upsert` is
`true`, the consumer overwrites the target.

When `target` selects a `record_field`, `target` and `value` MUST satisfy the
field's static constraints or the policy MUST be rejected as a
[compilation error](#compilation-errors):

- `LOG_RECORD_FIELD_BODY`: any `ScalarValue` variant (sets `LogRecord.body`).
- `LOG_RECORD_FIELD_SEVERITY_TEXT` and `LOG_RECORD_FIELD_EVENT_NAME`:
  `string_value` only.
- `LOG_RECORD_FIELD_SEVERITY_NUMBER`: `int_value` in the range `1` to `24` only.
- `LOG_RECORD_FIELD_TRACE_ID` and `LOG_RECORD_FIELD_SPAN_ID`: read-only; not
  valid mutation targets.

### Remove

```
LogRemove { target: LogAttributeSelector }  // REQUIRED
```

A target that is absent yields no change. `LogRemove` deletes `log_attribute`
and `body_field` entries only; first-class `record_field` values cannot be
removed (use `LogRedact` with `replacement: ""` to clear a string record field).

### Redact

```
LogRedact {
  target:      LogTargetSelector  // REQUIRED
  // mask (OPTIONAL; defaults to literal "[REDACTED]" when unset):
  replacement: string
  // pattern (OPTIONAL; masks the whole field value when unset):
  regex:       string
}
```

`LogRedact` wraps `replacement` in an optional `mask` oneof and `regex` in an
optional `pattern` oneof so future masking strategies (such as cryptographic
hashing) and pattern matchers (such as built-in PII detectors) can be added as
new variants without breaking generated code.

A target that is absent yields no change. For first-class record fields, an
unset `LOG_RECORD_FIELD_BODY` (empty `AnyValue` or `""`), empty
`LOG_RECORD_FIELD_SEVERITY_TEXT` (`""`), or empty `LOG_RECORD_FIELD_EVENT_NAME`
(`""`) is treated as absent and yields no change rather than being replaced with
`replacement`.

Targeting a non-string or read-only record field
(`LOG_RECORD_FIELD_SEVERITY_NUMBER`, `LOG_RECORD_FIELD_TRACE_ID`,
`LOG_RECORD_FIELD_SPAN_ID`) MUST be rejected as a
[compilation error](#compilation-errors), whether or not `pattern` is set.

When `pattern` (`regex`) is unset, the consumer replaces the whole target value
with the string `replacement` (defaulting to `"[REDACTED]"` when `mask` is
unset) on string record fields (`LOG_RECORD_FIELD_SEVERITY_TEXT`,
`LOG_RECORD_FIELD_EVENT_NAME`) and `AnyValue` targets (`LOG_RECORD_FIELD_BODY`,
`log_attribute`, `body_field`).

When `regex` is set, the consumer evaluates the
[RE2 expression](https://github.com/google/re2/wiki/Syntax) against the current
string value of the target. Implementation support for `LogRedact.regex` is
**RECOMMENDED** (`SHOULD`), though **OPTIONAL** for conformance: a consumer that
does not support `regex` MUST still support whole-field redaction (`regex`
unset) and MUST reject any policy that sets `LogRedact.regex` as a
[compilation error](#compilation-errors) (keeping the entire policy inert)
rather than ignoring the operation or replacing the whole field value.

When `regex` is supported and set:

- A consumer MUST reject an empty `regex` (`""`) as a compilation error; leave
  `pattern` unset for whole-field redaction.
- A consumer MUST reject a pattern that RE2 syntax does not accept, such as a
  backreference or a lookaround assertion.
- Without the flag `(?m)`, `^` matches only at the start of the target value,
  and `$` matches only at its end (`$` MUST NOT match before a trailing
  newline).
- An expression that does not match yields no change.
- An expression that matches replaces **every** non-overlapping full match, not
  only the first one.
- A capture group supplies text for the template. A capture group MUST NOT widen
  or narrow the replaced range.
- An `AnyValue` target (`LOG_RECORD_FIELD_BODY`, `log_attribute`, or
  `body_field`) whose runtime value is not a string yields no change.

When `regex` is set, `replacement` is a template. A consumer MUST support:

| Syntax           | Expands to                |
| ---------------- | ------------------------- |
| `$0`             | The full match.           |
| `$1` - `$99`     | A numbered capture group. |
| `${1}` - `${99}` | A numbered capture group. |
| `${name}`        | A named capture group.    |
| `$$`             | A literal dollar sign.    |

A reference to an absent capture group MUST expand to the empty string.

## Metric Filter Policy

`MetricFilterPolicy` keeps or drops a metric stream, or single data points of a
metric stream.

```
MetricFilterPolicy {
  matches: MetricMatcher[]  // REQUIRED, at least one
  action:  Action           // REQUIRED
}
```

### Granularity

The matchers set the granularity:

- **Instrument level.** When every matcher selects `descriptor_field`,
  `resource_attribute`, `scope_attribute`, or `scope_field`, the action applies
  to every data point in the metric stream.
- **Data point level.** When any matcher selects `datapoint_attribute`, the
  action applies to each matching data point on its own. A drop prunes the
  matching data points and leaves the rest of the stream in place.

Filter precedence (`ACTION_KEEP` overrides `ACTION_DROP`) resolves per data
point across both instrument-level and data-point-level policies. When no
data-point-level `ACTION_KEEP` policy can match a stream, a consumer MAY
short-circuit and drop the entire stream at the instrument level.

A consumer that prunes every data point of a metric stream MUST drop the empty
metric. A consumer MUST also drop a `ScopeMetrics` or a `ResourceMetrics` that
the prune leaves empty.

### Metric Selectors

| Variant               | Type                    |
| --------------------- | ----------------------- |
| `descriptor_field`    | `MetricDescriptorField` |
| `datapoint_attribute` | `AttributePath`         |
| `resource_attribute`  | `AttributePath`         |
| `scope_attribute`     | `AttributePath`         |
| `scope_field`         | `ScopeField`            |

`MetricDescriptorField` values:

| Value                                             | Read as                                                                                                     |
| ------------------------------------------------- | ----------------------------------------------------------------------------------------------------------- |
| `METRIC_DESCRIPTOR_FIELD_NAME`                    | The metric name.                                                                                            |
| `METRIC_DESCRIPTOR_FIELD_DESCRIPTION`             | The description.                                                                                            |
| `METRIC_DESCRIPTOR_FIELD_UNIT`                    | The unit.                                                                                                   |
| `METRIC_DESCRIPTOR_FIELD_TYPE`                    | `"GAUGE"`, `"SUM"`, `"HISTOGRAM"`, `"EXPONENTIAL_HISTOGRAM"`, or `"SUMMARY"`.                               |
| `METRIC_DESCRIPTOR_FIELD_AGGREGATION_TEMPORALITY` | `"DELTA"` or `"CUMULATIVE"`. A type that carries no temporality does not match.                             |
| `METRIC_DESCRIPTOR_FIELD_IS_MONOTONIC`            | A boolean. `exists` is true for every Sum and false for every other type, which matches no other predicate. |

## Span Sampling Policy

`SpanSamplingPolicy` samples a span by probability. It follows the
[OpenTelemetry probability sampling specification](https://opentelemetry.io/docs/specs/otel/trace/tracestate-probability-sampling/).

```
SpanSamplingPolicy {
  matches:  SpanMatcher[]   // OPTIONAL; if empty, matches all spans
  sampling: SamplingConfig  // REQUIRED
}

SamplingConfig {
  percentage:         double        // REQUIRED, 0 to 100
  mode:               SamplingMode  // OPTIONAL, defaults to SAMPLING_MODE_EQUALIZING
  sampling_precision: uint32        // OPTIONAL, defaults to 4, range 1 to 14
}
```

A consumer compares a 56-bit randomness value R (read from the `rv` sub-key of
the `ot` tracestate entry when present, or else from the least-significant 56
bits of the `trace_id`) against a rejection threshold T, and keeps the span when
R is greater than or equal to T. The percentage sets the threshold:

```
T = (1 - percentage / 100) * 2^56
```

A `percentage` of 0 drops every matching span. A `percentage` of 100 does not
drop any matching spans, although they may be dropped by a different matching
sampling policy. A value outside the range 0 to 100 is invalid.

A consumer evaluates each span on its own and MUST NOT reassemble a trace. A
dropped span therefore leaves its children behind, with a parent span id that
names a span no longer in the stream. A consumer SHOULD document this effect.

`SpanSamplingPolicy` restricts its selectors to fields available at span
creation (head) so SDKs can evaluate it at `StartSpan` and propagate the
updated `tracestate` to downstream spans. The span id is not one of them: the
[SDK sampler](https://opentelemetry.io/docs/specs/otel/trace/sdk/#shouldsample)
runs before the span id is generated and does not receive it, so
`SpanRecordField` has no span id value. Post-creation enforcement (such as in a
Collector) cannot propagate downstream and may leave child spans orphaned;
post-creation fields (span id) and post-completion fields (status, events,
links) are deferred to `SpanFilterPolicy`.

### Span Selectors

| Variant              | Type              |
| -------------------- | ----------------- |
| `record_field`       | `SpanRecordField` |
| `span_attribute`     | `AttributePath`   |
| `resource_attribute` | `AttributePath`   |
| `scope_attribute`    | `AttributePath`   |
| `scope_field`        | `ScopeField`      |

`SpanRecordField` values:

| Value                              | Read as                                                                                                                                              |
| ---------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------- |
| `SPAN_RECORD_FIELD_NAME`           | The span name.                                                                                                                                       |
| `SPAN_RECORD_FIELD_TRACE_ID`       | 32-character lowercase hexadecimal text.                                                                                                             |
| `SPAN_RECORD_FIELD_PARENT_SPAN_ID` | 16-character lowercase hexadecimal text. A root span reads the empty text, and `exists` reports false.                                               |
| `SPAN_RECORD_FIELD_TRACE_STATE`    | The W3C tracestate.                                                                                                                                  |
| `SPAN_RECORD_FIELD_KIND`           | `"INTERNAL"`, `"SERVER"`, `"CLIENT"`, `"PRODUCER"`, or `"CONSUMER"`. A span with an unset kind reads `"INTERNAL"`, and `exists` always reports true. |

### Sampling Modes

| Mode                         | Description                                                                                                                               |
| ---------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------- |
| `SAMPLING_MODE_EQUALIZING`   | Raises every span to one common threshold. A span whose arriving threshold is already more restrictive keeps that threshold. The default. |
| `SAMPLING_MODE_PROPORTIONAL` | Multiplies the arriving probability by `percentage`. Reduces traffic by a fixed factor whatever the arriving threshold.                   |

### Tracestate Handling

A consumer MUST follow the
[OpenTelemetry tracestate handling specification](https://opentelemetry.io/docs/specs/otel/trace/tracestate-handling/#sampling-threshold-value-th)
so that several stages can sample one trace:

- For a kept (sampled) span, the consumer MUST encode the threshold in the `th`
  sub-key of the `ot` tracestate entry. For a dropped span (including
  `percentage: 0`), the consumer MUST NOT encode `th`, and if it propagates the
  span context (such as an SDK), MUST remove any `th` sub-key from the `ot`
  tracestate entry.
- The threshold is a 56-bit value, encoded as 1 to 14 lowercase hexadecimal
  digits with trailing zeros removed. `sampling_precision` sets the digit count.
- A downstream sampler MAY raise a threshold. A downstream sampler MUST NOT
  lower one.

## Evaluation Model

### Stages

> [!NOTE]
> The stages below describe the policy types defined here. They do not limit
> where future policy types can run.

A future standard policy type MUST specify what it evaluates, when it runs,
which inputs are available at that point, and how its decisions interact with
other applicable policies. For example, a source enablement policy can run
before a record exists, and an export policy can run after local processing.
These are separate decisions from sampling or filtering the record.

```
                 ┌────────┐   ┌────────┐   ┌───────────┐
Telemetry ──────▶│ Filter │──▶│ Sample │──▶│ Transform │──▶ Out
                 └────────┘   └────────┘   └───────────┘
                  logs         traces        logs
                  metrics
```

A consumer MAY evaluate policies concurrently within a stage. Policies are
independent, so a stage needs no coordination.

Telemetry that a stage removes MUST NOT reach a later stage.

### Precedence

**Default disposition.** Telemetry that no policy matches passes through
unchanged.

**Filter stage.** This stage applies to logs and to metrics. Among the filter
policies that match one record:

1. When any policy states `ACTION_KEEP`, the consumer keeps the record.
2. Otherwise, when any policy states `ACTION_DROP`, the consumer drops the
   record.
3. Otherwise the record continues unchanged.

`ACTION_KEEP` is an exemption, not an allowlist: it protects matching records
from `ACTION_DROP` but does not drop records that fail to match.

To keep only records that satisfy all of several conditions (an allowlist), write one
`ACTION_DROP` policy per condition, with each condition negated. This drops a
record if any required condition fails, unless an `ACTION_KEEP` policy matches.
Do not put the negated conditions in a single `ACTION_DROP` policy: its
matchers are combined with AND, so it would drop records only when every
required condition fails.

**Sampling stage.** This stage applies to traces. Among the sampling policies
that match one span, the consumer applies the **most restrictive**
configuration, which is the one with the highest threshold T, and so the lowest
effective probability. When the policies tie on threshold, the consumer MAY
apply any one of them.

A span therefore has no keep-overrides-drop rule. A `percentage` of 100 states
an intent to keep, but a policy with a lower percentage still wins, because a
higher percentage has no sound claim over a lower one.

**Transform stage.** Every matching transform policy contributes its operations.
The operations run in the order `rename`, `add`, `remove`, `redact` across the
union of all matching policies. Within each operation stage, operations across
matching policies MUST execute in ascending lexicographical (UTF-8 byte) order
of `Policy.id`, and in list order within each policy's operation list.

This rule set is commutative with respect to policy batch order: the outcome
does not depend on the order in which policies arrive on the wire.

### Match Outcome Semantics

When a consumer tracks policy evaluation and match outcomes for observability or
diagnostics, it SHOULD track both:

1. **Evaluated data (denominator)**: Every telemetry datum (one log record, one
   metric data point, or one span) that enters policy evaluation for a signal,
   before the filter, sampling, and transform stages run. A metric data point is
   the unit for metrics, not a metric stream. This count includes data that are
   subsequently dropped, sampled out, or transformed, as well as data that no
   policy matches, providing the denominator needed to interpret per-policy
   match counts.
2. **Per-policy match outcomes**: For each policy that matches a telemetry
   datum, one of two outcomes under the [precedence](#precedence) rules above:
   - **`hit`**: The final decision for the stage honored the intent of the
     matching policy.
   - **`miss`**: Another matching policy in the same stage overrode the intent
     of the policy.

| Stage & Situation                                      | `hit`                            | `miss`                                |
| ------------------------------------------------------ | -------------------------------- | ------------------------------------- |
| Filter: keep and drop policies match; record is kept.  | Every matching keep policy.      | Every matching drop policy.           |
| Filter: only keep policies match; record is kept.      | Every matching keep policy.      | None.                                 |
| Filter: only drop policies match; record is dropped.   | Every matching drop policy.      | None.                                 |
| Sampling: decision does not drop the span.             | Every matching sampling policy.  | None.                                 |
| Sampling: decision drops the span.                     | The most restrictive policy.     | Every other matching sampling policy. |
| Transform: record survives filter and policy matches.  | Every matching transform policy. | None.                                 |

A transform policy is not evaluated against a record that was dropped in the
filter stage.

How a consumer reports these counts and outcomes is outside the scope of this
document.

## Validation and Error Handling

A consumer MUST be fail-open. A malformed, invalid, or failing policy MUST NOT
cause telemetry loss and MUST NOT modify telemetry incorrectly. A consumer MUST
isolate an error to the offending policy. Every other policy continues to run.

### Parse Errors

A policy that a consumer cannot decode from its serialized form MUST be skipped.
The consumer MUST continue to parse and run every other policy.

### Compilation Errors

A consumer validates each policy independently before it applies the policy to
telemetry. A policy is invalid when any of these hold:

| Condition                                                                                                                                                             | Example                                                         |
| --------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------- |
| The policy `id` is empty, or more than one policy in the batch shares it.                                                                                             | `id: ""`                                                        |
| The policy `definition` is unset.                                                                                                                                     | an empty `definition` oneof                                     |
| A policy uses a policy type or `custom_policy` `type_url` that the consumer does not support, `custom_policy` cannot be unpacked, or its unpacked payload is invalid. | an unrecognized `custom_policy` `@type`                         |
| A filter policy has an empty `matches` list.                                                                                                                          | `matches: []` on a filter policy                                |
| A matcher sets no target.                                                                                                                                             | an empty `target` oneof                                         |
| A matcher sets no predicate.                                                                                                                                          | an empty `predicate` oneof                                      |
| A selector names an unspecified enum value.                                                                                                                           | `LOG_RECORD_FIELD_UNSPECIFIED`                                  |
| An attribute path is empty or contains an empty segment.                                                                                                              | `log_attribute: []`, `log_attribute: [""]`                      |
| A `regex` predicate or a `redact` pattern is not valid RE2, or `LogRedact.regex` is empty.                                                                            | `regex: "([a-z"`, `redact: [{ regex: "" }]`                     |
| A policy uses an optional predicate, target, or operation that the consumer does not support.                                                                         | `predicate: { regex: "..." }` on a consumer without RE2 support |
| A policy or sub-message carries an unrecognized enum value, `oneof` variant, or unknown field.                                                                        | a field from a newer schema version                             |
| A typed value is unset, or a `double_value` is non-finite (`NaN`, `+Inf`, `-Inf`).                                                                                    | an empty `ScalarValue`, `double_value: NaN`                     |
| A filter policy has an unset action.                                                                                                                                  | `action` absent                                                 |
| A sampling policy has an unset `sampling` or `percentage`.                                                                                                            | `percentage` absent                                             |
| A sampling configuration is out of range.                                                                                                                             | `percentage: 150`, `sampling_precision: 0`                      |
| A transform policy carries no operation.                                                                                                                              | no `rename`, `add`, `remove`, or `redact`                       |
| A transform target, `rename` selector, or `add` source is unset.                                                                                                      | an empty `target`, `from`, `to`, or `source` oneof              |
| A `LogRename` has overlapping ancestor/descendant `from` and `to` paths in the same root.                                                                             | `from: ["a"]`, `to: ["a", "b"]`                                 |
| A `LogAdd` or `LogRedact` targets a read-only or incompatible `record_field`, or `LogAdd` sets an invalid value type or severity range.                               | `add` with `SEVERITY_NUMBER: 99`, `redact` on `TRACE_ID`        |

A consumer:

- MUST keep an invalid policy inert (atomic fail-open). The policy MUST NOT
  match, keep, drop, sample, or transform any telemetry.
- MUST reject the **entire policy** when it uses an unsupported optional
  capability (such as `Predicate.regex` or `LogRedact.regex`) or carries an
  unrecognized `oneof` variant, enum value, or unknown wire field. A consumer
  MUST NOT ignore an individual unsupported matcher (which would widen an ANDed
  `matches` list and match telemetry the author did not intend) or ignore an
  individual unsupported operation (which would partially apply a policy). A
  matcher that fails to compile MUST NOT fall back to a permissive value.
- MUST NOT abort the compilation of the other policies in the same batch.
- MUST reject every policy that shares a duplicated `id` within a batch, not
  only the second and later occurrences. Keeping the first occurrence would make
  the outcome depend on the order of the batch on the wire. Uniqueness applies
  to every policy in the batch regardless of `enabled`: a disabled policy that
  shares an `id` with an enabled policy makes both invalid.
- SHOULD collect every validation error for a policy rather than stop at the
  first, so that an operator can correct the whole policy in one pass.
- SHOULD report each error with its location within the policy, for example
  `matches[0]: attribute path is empty`.

### Runtime Errors

A runtime error occurs while a consumer applies a compiled, valid policy to one
record. The record MUST pass through unmodified by that policy. A runtime error
MUST NOT cause telemetry loss.

A type mismatch is not a runtime error. It is a non-match. See
[Predicates](#predicates).

## YAML Representation

Protocol Buffers (binary and canonical Protobuf JSON) is the wire format, so
consumers (such as SDKs) are NOT required to support YAML. When a policy server,
CLI, or documentation represents a policy in YAML (as in the examples below), the
YAML representation MUST use the [YAML 1.2 Core Schema](https://yaml.org/spec/1.2.2/#103-core-schema)
and map 1:1 onto the canonical Protobuf JSON schema (matching how
[OpenTelemetry Declarative Configuration](https://opentelemetry.io/docs/specs/otel/configuration/data-model/)
maps YAML 1.2 files onto its JSON Schema).

**Drop debug logs from one service.**

```yaml
id: drop-checkout-debug-logs
name: Drop checkout debug logs
log_filter:
  matches:
    - target: { resource_attribute: { path: ["service.name"] } }
      predicate: { equals: { string_value: checkout-api } }
    - target: { record_field: LOG_RECORD_FIELD_SEVERITY_TEXT }
      predicate: { equals: { string_value: DEBUG } }
  action: ACTION_DROP
```

**Always keep error logs, whatever another policy says.**

```yaml
id: keep-error-logs
name: Keep error logs
log_filter:
  matches:
    - target: { record_field: LOG_RECORD_FIELD_SEVERITY_NUMBER }
      predicate: { gte: { int_value: 17 } }
  action: ACTION_KEEP
```

**Redact an authorization header in place.**

```yaml
id: redact-http-auth-header
name: Redact HTTP authorization headers
log_transform:
  matches:
    - target:
        log_attribute:
          path: ["http", "request", "headers", "authorization"]
      predicate: { exists: {} }
  redact:
    - target:
        log_attribute:
          path: ["http", "request", "headers", "authorization"]
      regex: '(?i)^(bearer\s+).+$'
      replacement: "$1[REDACTED]"
```

**Prune healthy data points but keep the metric stream.**

```yaml
id: drop-ok-status-datapoints
name: Drop 200-status data points
metric_filter:
  matches:
    - target: { datapoint_attribute: { path: ["http.response.status_code"] } }
      predicate: { equals: { int_value: 200 } }
  action: ACTION_DROP
```

**Drop every histogram.**

```yaml
id: drop-histograms
name: Drop histogram metrics
metric_filter:
  matches:
    - target: { descriptor_field: METRIC_DESCRIPTOR_FIELD_TYPE }
      predicate: { glob: "*HISTOGRAM" }
  action: ACTION_DROP
```

**Drop health-check spans outright.**

```yaml
id: drop-health-check-spans
name: Drop health check spans
span_sampling:
  matches:
    - target: { span_attribute: { path: ["http.route"] } }
      predicate: { glob: "/health*" }
  sampling:
    percentage: 0.0
```

**Sample database spans at 5 percent.**

```yaml
id: sample-database-spans
name: Sample database spans at 5 percent
span_sampling:
  matches:
    - target: { span_attribute: { path: ["db.system.name"] } }
      predicate: { exists: {} }
  sampling:
    percentage: 5.0
    mode: SAMPLING_MODE_EQUALIZING
```

## Conformance

A consumer conforms to this specification when it:

1. Parses a valid policy as this document defines it.
2. Evaluates a matcher with the specified target, predicate, and negation
   semantics.
3. Applies the [precedence](#precedence) rules across the filter, sampling, and
   transform stages.
4. Runs the transform operations in the order `rename`, `add`, `remove`,
   `redact`, ordered by ascending `Policy.id` within each operation stage.
5. Stays fail-open for every error condition.
6. Honors the `enabled` field.
7. Validates a policy per the [compilation error](#compilation-errors) rules,
   keeps an invalid policy inert, and does not abort a valid policy in the same
   batch.

A consumer MAY support a subset of the standard policy types defined in this
document, and MAY also support additional custom or experimental policy types
via `Policy.custom_policy` (`google.protobuf.Any`). Supporting custom policy
types does not make a consumer non-conformant, provided that:

- Custom policies obey the [Design Principles](#design-principles), including
  fail-open error isolation and honoring `Policy.enabled`.
- A consumer that does not recognize or support a policy type (including an
  unrecognized `custom_policy.type_url`) keeps that policy inert without
  affecting other policies in the `PolicySet`.
- The consumer documents every standard policy type and feature it does not
  support, as well as any custom policy types it supports.

Implementation support for `Predicate.regex` and `LogRedact.regex` is
RECOMMENDED (`SHOULD`), though OPTIONAL for conformance; a consumer MAY omit
optional capabilities when infeasible. When a policy uses a policy type,
`custom_policy.type_url`, optional capability, target, operation, or wire field
that the consumer does not support, the consumer MUST reject the entire policy
as a [compilation error](#compilation-errors) (keeping the policy inert) and
MUST NOT ignore an individual matcher or operation. A consumer MUST document
every policy type, feature, and optional capability it does not support.

## Implementation Notes

This section is informative. It records guidance that the normative sections
above imply but do not state, and it does not add a requirement.

### Choosing a Regular Expression Engine

Implementation support for `Predicate.regex` and `LogRedact.regex` is
**recommended** (`SHOULD`), though **optional** for conformance. Consumers that
already include or can feasibly depend on a linear-time RE2-compatible engine
(such as Collectors and SDKs in languages with native or lightweight RE2
support) SHOULD support `regex`, whereas SDKs in languages without a
standard-library linear-time RE2 engine may omit `regex` to avoid adding a
third-party dependency, implementing `Predicate.glob` and rejecting policies
that set `regex` at compilation time.

For consumers that support `regex`, this document names RE2 as the required
**syntax**, not as a required library. A consumer MAY use any engine that
accepts the RE2 grammar and agrees with the semantics under
[Predicates](#predicates). The two regular expression fields place different
demands on that engine.

| Field             | Needs                                                                                                    |
| ----------------- | -------------------------------------------------------------------------------------------------------- |
| `Predicate.regex` | One boolean answer: does the pattern match anywhere in the value.                                        |
| `LogRedact.regex` | The range of every non-overlapping match, plus each capture group that the `replacement` template reads. |

A high-throughput consumer (such as a Collector) with a large policy set may scan
one value against many patterns. A multiple-pattern engine, such as
[Hyperscan](https://intel.github.io/hyperscan/dev-reference/), answers every
`Predicate.regex` in one pass over the value, where a single-pattern engine
needs one pass per pattern. That is a sound optimization, within these limits:

- **Captures are unavailable.** Hyperscan parses a capture group and then
  ignores it. It therefore cannot serve `LogRedact.regex`. A consumer that uses
  a multiple-pattern engine for the predicate still needs RE2, PCRE2, or an
  equivalent engine for the redact operation.
- **Anchors need care.** Hyperscan follows the PCRE rule, under which `$`
  matches before a trailing newline. A consumer MUST override that behavior to
  satisfy the normative rule in [Predicates](#predicates).
- **Unicode is opt-in.** Hyperscan treats a pattern as bytes until the verbs
  `(*UTF8)` and `(*UCP)` are set. A consumer that accepts a pattern with a
  Unicode class MUST set them.
- **Bounded repeats have limits.** A wide bound such as `a{1,60000}` compiles
  under RE2 and MAY fail to compile under Hyperscan. A consumer MUST treat such
  a failure as a [compilation error](#compilation-errors) for that one policy,
  and MUST keep every other policy running.
- **Lazy quantifiers change nothing.** Hyperscan accepts `*?` and then ignores
  it. A boolean answer does not depend on greed, so the result still agrees with
  RE2.

A common arrangement uses a multiple-pattern engine as a prefilter over the
whole policy set, then evaluates only the patterns that engine reports against a
single-pattern engine. The prefilter MUST NOT change any outcome. It only avoids
work.

### Identifier Comparison

[Identifier Fields](#identifier-fields) defines a trace id, a span id, and a
parent span id as hexadecimal text. That is the authoring contract, not a
required runtime representation. A consumer SHOULD decode the literal in the
policy to raw bytes once, when it compiles the policy, and then compare 8 or 16
raw bytes per record. Rendering the identifier of every record to a 32-character
string, only to compare strings, is far more expensive and yields the same
answer.

## Design Decisions and Tradeoffs

This section records each decision that resolves a difference between the input
designs, together with what the decision costs.

### One atomic policy type per intent

**Decision.** Each intent gets its own top-level message: `LogFilterPolicy`,
`LogTransformPolicy`, `MetricFilterPolicy`, and `SpanSamplingPolicy`, plus a
`google.protobuf.Any custom_policy = 100` extension point on `Policy.definition`
for custom or experimental policy types. A standard policy carries one matcher
list and one action.

**Tradeoff.** Four standard wire types instead of one per signal. A single
record that needs both a filter rule and a transform rule now needs two
policies, and the matcher list is duplicated between them. In exchange, each
policy stays small, its validity is decidable on its own, a new standard intent
lands as a new `oneof` variant (in the `10..99` range) rather than as a new
mode inside an existing type, and implementations can experiment with or ship
custom policy types via `custom_policy` without forking the envelope schema or
sacrificing conformance.

### The `Policy` envelope is mandatory

**Decision.** Every policy is carried inside the `Policy` envelope (`id`,
`name`, `description`, `enabled`, `labels`, and a `oneof definition` over the
policy types). Bare policy messages without the envelope are not used on the
wire.

**Tradeoff.** A transport such as xDS or OpAMP that already has an outer
resource identifier still carries `Policy.id` inside the payload. In exchange,
consumers only ever decode one canonical envelope type, `enabled` is always
available, and `Policy.id` is guaranteed to exist for deterministic transform
ordering and observability.

### A typed action, not a polymorphic keep string

**Decision.** A filter policy carries `optional Action action`, which is
`ACTION_KEEP` or `ACTION_DROP`. Sampling is a separate policy type with its own
typed configuration.

**Tradeoff.** The single, compact `keep` field that spelled `all`, `none`,
`50%`, and `100/s` is gone. Each of those now needs a distinct type, and two of
them are deferred. In exchange there is no string grammar to parse, no casing
bug, no ambiguity between an unset action and a default one, and a control plane
can validate a policy without a parser. `optional` gives explicit field presence
so declarative tooling tells "not configured" from "set to the zero value".

### Keep overrides drop, most restrictive within sampling

**Decision.** In the filter stage, which covers logs and metrics, `ACTION_KEEP`
always wins over `ACTION_DROP`. In the sampling stage, which covers traces, the
most restrictive configuration applies.

**Tradeoff.** A blanket keep policy can silently defeat a later drop policy, so
an author who wants a hard drop must be sure no keep policy matches the same
records. A "most restrictive wins" rule would make a drop unconditional instead.
The chosen rule is commutative, matches the safe-by-default principle, and gives
an operator one clear way to protect critical telemetry, such as error logs,
from a broad cost-control rule. Within sampling, "most restrictive" is the only
sound rule, because a higher percentage has no meaningful claim over a lower
one.

### Initial trace policy: span sampling

**Decision.** Currently one trace policy type is defined, `SpanSamplingPolicy`.
A `percentage` of 0 drops matching spans. A `percentage` of 100 does not
drop spans by itself or override a more restrictive decision.

**Tradeoff.** A span gets no exemption rule. A policy that states 100 percent
still loses to a policy that states 5 percent, so an author cannot protect a
span from a broad sampling rule the way `ACTION_KEEP` protects a log record. A
separate deterministic span filter would restore that, at the cost of a second
trace policy type and a second precedence rule for one signal. Sampling already
covers both ends of the range, so the extra type earns nothing until a concrete
need for the exemption appears. See [Deferred Features](#deferred-features).

### One shared predicate message

**Decision.** `Predicate` is defined once in `common.proto` and reused by
`LogMatcher`, `MetricMatcher`, and `SpanMatcher`.

**Tradeoff.** One extra level of message nesting on the wire, and one more
allocation per matcher in a naive decoder. In exchange the nine predicate
variants are defined once rather than three times, and they cannot drift apart
as new signals arrive.

### The target is a message, not an inline oneof

**Decision.** A matcher holds a `<Signal>FieldSelector` message rather than a
`oneof` on the matcher itself.

**Tradeoff.** Another level of nesting. In exchange `LogRedact` and `LogAdd`
share `LogTargetSelector`, and `LogRename` and `LogRemove` reuse
`LogAttributeSelector` rather than repeating inline `oneof` definitions across
every message.

### The target never carries the expected value

**Decision.** A metric type, an aggregation temporality, a monotonicity flag,
and a span kind are all first-class **fields** on the selector, read by a normal
predicate against their canonical uppercase name.

**Tradeoff.** `descriptor_field: TYPE` with
`equals: { string_value: "HISTOGRAM" }` is longer to write than
`metric_type: HISTOGRAM`, and it trades an enum for a string, so a
typo is caught at evaluation time rather than at compile time. In exchange the
predicate set stays universal, a matcher never needs a dummy predicate, and one
matcher can span several values with `glob: "*HISTOGRAM"`. Placing the
expected value in the target also makes `negate` and the comparison predicates
meaningless for those fields, which the chosen form avoids.

### `exists` is `google.protobuf.Empty`

**Decision.** `exists` takes `google.protobuf.Empty`. Absence is expressed by
pairing `exists` with `negate: true`.

**Tradeoff.** `exists: {}` reads worse in YAML than `exists: true`. In exchange
the state `exists: false` combined with `negate: true`, which is a double
negative with no agreed meaning, becomes unrepresentable.

### A small predicate set

**Decision.** The predicate set is `exists`, `equals`, `glob`, `gt`, `gte`,
`lt`, `lte`, `contains`, and recommended (optional) `regex`. There is no
`exact`, no `starts_with`, no `ends_with`, and no matcher-level
`case_insensitive` flag.

**Tradeoff.** A prefix match now reads `glob: "/api/*"` rather than
`starts_with: "/api/"`, and a suffix match reads `glob: "*.json"` rather than
`ends_with: ".json"`. In exchange there are fewer variants to define, document,
and test, while prefix and suffix patterns remain trivial for a consumer to
recognize and optimize. `exact` is dropped entirely because `equals` with a
`string_value` covers it.

### Required `glob` and recommended (optional) `regex` (RE2)

**Decision.** Every consumer MUST support `Predicate.glob` (`*` and `?` wildcard
matching aligned with `IncludeExclude` in OpenTelemetry Declarative
Configuration). Implementation support for `Predicate.regex` and
`LogRedact.regex` (RE2 syntax) is RECOMMENDED (`SHOULD`), though OPTIONAL for
conformance. A consumer that does not support `regex` rejects any policy that
uses it as a compilation error (keeping the entire policy inert).

**Tradeoff.** Most OpenTelemetry SDK languages ship backtracking PCRE-family
regular expression engines in their standard libraries rather than linear-time
RE2 engines, so requiring RE2 across all consumers would force most SDKs to add
a third-party dependency. Wildcard `glob` matching is trivial to implement in
every language with zero external dependencies and covers common attribute,
name, and route matching, while recommended (optional) `regex` covers
unstructured log matching and substring redaction (`LogRedact`) for Collectors
and SDKs that support RE2.

### `regex` is an unanchored partial match

**Decision.** A `regex` predicate is an unanchored partial match, as Go
`regexp.MatchString` and OTTL `IsMatch` define it, whereas `glob` is a
full-string match, as `IncludeExclude` in OpenTelemetry Declarative
Configuration defines it.

**Tradeoff.** An author who expects full-string semantics on `regex` will write
a pattern that matches more than intended until they add `^` and `$`. Leaving
the question open was the larger risk: two conformant consumers could otherwise
disagree on the same policy.

### Identifier fields are matched as hexadecimal text

**Decision.** A trace id, a span id, and a parent span id are read as canonical
lowercase hexadecimal text by every predicate. There is no separate hexadecimal
value variant.

**Tradeoff.** A consumer that stores an identifier as raw bytes must either
render it or, as recommended, decode the literal once at compile time. A
dedicated `hex_value` variant would make the byte comparison explicit on the
wire. The chosen form gives one representation per field, so `equals`, `glob`,
`regex`, and `contains` all agree on what an identifier looks like, and an
author never has to know whether a given field is bytes or a string.

### `contains` is typed and covers arrays

**Decision.** `contains` takes a `ScalarValue`. It tests array membership, string
substring, and bytes subsequence, according to the type of the target.

**Tradeoff.** One name now carries three meanings, which a reader must learn. In
exchange a policy can match an element of an array attribute, which no
string-only form can express, and the predicate set gains no extra variant.

### An attribute path

**Decision.** Every attribute and structured body selector takes an
`AttributePath`.

**Tradeoff.** A path costs a list allocation where a flat string key would not,
and the overwhelming majority of OpenTelemetry attributes are flat keys. A
consumer can specialize the single-segment case, whereas a flat string would
have made a nested map unreachable without a later breaking change.

### Metric granularity follows the matchers

**Decision.** A matcher on `datapoint_attribute` shifts the action to the data
point level. Otherwise the action applies to the whole metric stream. A prune
that empties a metric drops the metric and any container it empties.

**Tradeoff.** The granularity is implicit in the matcher list, so an author
changes it by accident when they add a data point matcher to a stream-level
policy. A separate granularity field would be explicit but would allow an
invalid combination, such as a stream-level action driven by a data point
matcher. Leaving the rule undefined was not an option: a cardinality-control
policy that drops a whole metric stream when one data point matches destroys far
more telemetry than the author intends.

### Scope fields are shared, resource schema URL is removed

**Decision.** `ScopeField` holds the scope name, version, and schema URL, and
every signal shares it. There is no selector for the resource schema URL.

**Tradeoff.** A policy that matched on a resource schema URL can no longer be
expressed. The field is deprecated in the OpenTelemetry data model, so carrying
a selector for it would encode a dependency on a field that is on its way out.
Sharing `ScopeField` also fixes an asymmetry in which the scope name and version
were reachable for metrics and traces but not for logs.

### Log sampling and rate limiting are deferred

**Decision.** This version defines no percentage sampling and no rate limit for
logs.

**Tradeoff.** Three real capabilities are absent: percentage sampling for logs,
a rate limit expressed as a count per window, and the consistent-sampling key
that keeps every log line of one request together. A cost-control policy set
must express those through a drop rule or through a component outside this
specification. They return as a `LogSamplingPolicy`, which needs no change to
any type defined here. See [Deferred Features](#deferred-features).

### A transform inserts a typed value

**Decision.** `LogAdd` wraps `ScalarValue value` in `oneof source` rather than
taking a bare string, and `LogRedact` wraps `replacement` in `oneof mask` and
`regex` in `oneof pattern`.

**Tradeoff.** Slightly more to write for the common case of inserting a string,
and one extra `oneof` wrapper in generated code. In exchange, a policy can
insert a boolean or a number without forcing a consumer to guess the intended
type from text, and future `LogAdd` value sources (such as copying from another
field), `LogRedact` masking strategies (such as cryptographic hashing), or
pattern matchers (such as built-in PII detectors) can be added as new `oneof`
variants without a source-breaking change in generated language stubs.

### Immutable correlation IDs and compile-time transform target validation

**Decision.** `LogRemove.target` uses `LogAttributeSelector` rather than
`LogTargetSelector`. `LOG_RECORD_FIELD_TRACE_ID` and `LOG_RECORD_FIELD_SPAN_ID`
are read-only for matching and are rejected at compile time in `LogAdd` and
`LogRedact`. Static `LogAdd` `record_field` type/range mismatches (such as a
non-string `SEVERITY_TEXT` or out-of-range `SEVERITY_NUMBER`) and `LogRedact`
targeting `LOG_RECORD_FIELD_SEVERITY_NUMBER` are also rejected at compile time.

**Tradeoff.** Policies cannot clear first-class log record fields via
`LogRemove` or rewrite trace and span correlation IDs via `LogAdd`. In exchange,
invalid first-class field deletions become unrepresentable in the protobuf
schema, distributed trace-to-log correlation cannot be silently corrupted by a
transform policy, and statically impossible `LogAdd`/`LogRedact` configurations
surface immediately as compilation errors instead of silently doing nothing at
runtime.

### The transport is out of scope

**Decision.** This document defines the policy schema and its evaluation
semantics. It does not define how a consumer receives a policy set or how it
reports the results.

**Tradeoff.** A conformant consumer still needs a transport binding. Binding the
schema to one transport, whether xDS, OpAMP, or a dedicated sync protocol, would
have blocked the others. The schema is transport-agnostic, so each binding can
land on its own.
<!-- TODO: Link to the policy specification in opentelemetry-specification once it exists. -->

## Deferred Features

These features are understood and intentionally absent. None requires a breaking
change to the types defined here.

| Feature                      | How it returns                                                                                          |
| ---------------------------- | ------------------------------------------------------------------------------------------------------- |
| Deterministic span filtering | A `SpanFilterPolicy` with an `Action`, the span id, and post-completion fields (status, events, links). |
| Tail-based trace sampling    | A `TraceSamplingPolicy` operating on a trace.                                                           |
| Log percentage sampling      | A `LogSamplingPolicy` with a sampling configuration.                                                    |
| Log rate limiting            | A rate configuration on `LogSamplingPolicy`.                                                            |
| Consistent sampling key      | A selector field on `LogSamplingPolicy`.                                                                |
| Metric rate adjustment       | A `MetricRatePolicy`, reusing `MetricMatcher`.                                                          |
| Resource transformation      | A `ResourceTransformPolicy` with optional signal selection.                                             |
| Metric transformation        | A `MetricTransformPolicy`, reusing `MetricFieldSelector`.                                               |
| Span transformation          | A `SpanTransformPolicy`, reusing `SpanFieldSelector`.                                                   |
| Span link matching           | A `link_trace_id` variant on `SpanFieldSelector`.                                                       |
| Metric value thresholds      | A data point value target on `MetricFieldSelector`.                                                     |
| Boolean expression trees     | Out of scope. Write several policies for OR semantics.                                                  |
| Self-observability metrics   | Metric and attribute definitions in `semantic-conventions`.                                             |
| Transport binding            | A separate document per transport.                                                                      |
| Policy provenance timestamps | Control plane metadata, outside the policy schema.                                                      |

## References

- [OpenTelemetry Specification](https://opentelemetry.io/docs/specs/otel/)
- [OpenTelemetry Log Data Model](https://opentelemetry.io/docs/specs/otel/logs/data-model/)
- [OpenTelemetry Probability Sampling](https://opentelemetry.io/docs/specs/otel/trace/tracestate-probability-sampling/)
- [OpenTelemetry Tracestate Handling](https://opentelemetry.io/docs/specs/otel/trace/tracestate-handling/)
- [OTEP 4738: Telemetry Policy](https://github.com/open-telemetry/opentelemetry-specification/blob/main/oteps/4738-telemetry-policy.md)
- [RE2 Regular Expression Syntax](https://github.com/google/re2/wiki/Syntax)
- [RFC 2119](https://www.rfc-editor.org/rfc/rfc2119)
- [W3C Trace Context](https://www.w3.org/TR/trace-context/)
