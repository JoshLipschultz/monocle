# CalcKit

Quick maths for the Monocle launcher: a pure-logic Swift package that evaluates
whatever has been typed so far, on every keystroke, and never crashes on
half-typed or malformed input. Hand-written tokenizer and Pratt parser; no
`NSExpression`, no AppKit, no network, no dependencies. Foundation only.

It does arithmetic, percentages, functions, unit conversion and (through an
injected rate provider) currency conversion, and it decides cheaply whether a
query is maths at all so that "safari" or "v2" never shows an answer.

## API

```swift
import CalcKit

let calc = Calculator(
    format: NumberFormat(locale: .current),   // or NumberFormat.standard ("1,234.5")
    rates: myRates                            // any RateProvider, or nil
)

if Calculator.looksLikeMath(query) {          // optional: evaluate() checks this itself
    if let r = calc.evaluate(query), !r.isTrivial {
        show(r.display)                       // "1,234.5", "3.106855961 mi", "92.35 EUR"
        onCopy { pasteboard.set(r.plain) }    // "1234.5"  (no grouping, no unit)
    }
}
```

| Type | What it is |
|---|---|
| `Calculator` | Value type, `Sendable`, no state. `init(format:rates:)`, `static looksLikeMath(_:) -> Bool`, `evaluate(_:) -> CalcResult?` |
| `CalcResult` | `value: Double`, `decimalValue: Decimal?`, `unit: String?`, `display`, `plain`, `isPartial`, `isTrivial` |
| `NumberFormat` | Decimal separator (`.` or `,`), grouping separator and grouping style, for reading input and writing output. `init(decimalSeparator:groupingSeparator:usesIndianGrouping:)`, `init(locale:)`, `.standard` |
| `RateProvider` | Protocol the host implements: `isCurrency(_ code:) -> Bool`, `rate(from:to:) -> Decimal?`. Called synchronously on the keystroke path, so it must answer from memory. `code` is always exactly three upper-case ASCII letters |
| `FixedRates` | A `RateProvider` over a table the host supplies (`base` + units per base). Contains no rates of its own |

`evaluate` returns `nil` whenever there is nothing to show: not maths, invalid,
division by zero, a domain error (`sqrt(-1)`), overflow, incompatible units,
an unknown currency or a missing rate. No error is ever surfaced.

- `isPartial`: the input was incomplete and this is the value of the complete
  part. `2+3*` gives 5, `(3*4` gives 12, `max(1,` gives 1, `5 km in` gives 5 km.
  When nothing is complete (`(`, `sqrt(`, `-`) the result is `nil`.
- `isTrivial`: nothing was computed; the answer is just the number, quantity
  or constant typed (`42`, `5 km`, `2+`, `e-`, `-pi`, `max 3`, `round 2`,
  `abs(5)`). The host should normally hide these. A constant on its own is an
  answer only when forced with `=` (`=pi`); `min`, `max`, `abs`, `round`,
  `floor` or `ceil` handing its single typed argument straight back has
  computed nothing (`sin(0)` and `sqrt(1)` are answers).
- `plain` uses the format's decimal separator, so a German user copies `0,3`.
- `value` is the number before display rounding (for a decimal result, the
  nearest `Double` to it: `0.1+0.2` gives exactly `0.3`; a decimal that had to
  round on the way, such as `1/3`, is kept to 30 significant digits);
  `display` is rounded for reading.

## What it understands

| | Examples |
|---|---|
| Operators | `+ - * / ^ %`, also `× ÷ − · **`, `mod`; parentheses; unary minus; `^` is right-associative and binds tighter than unary minus (`-2^2` is -4) |
| Implicit multiplication | `2(3+4)`, `2pi`, `(1+2)(3+4)`, `2 sqrt 16` |
| Numbers | `1,234.5`, `1.234,5`, `.5`, `2e3`, `1.5e-3`; with a space- or apostrophe-grouping format also `1 234,5` and `1'234.5`; with an Indian-grouping format also `12,34,567.5` |
| Constants | `pi` (`π`), `e` |
| Functions | `sqrt` (`√`), `sin cos tan asin acos atan` (radians; `sin(90°)` and `sin(30 deg)` work), `ln`, `log` (base 10; `log(x, base)`), `log10`, `log2`, `abs`, `round` (`round(x, places)`), `floor`, `ceil`, `min`, `max` (any number of arguments). Parentheses are optional for one argument: `sqrt 2`, `sqrt2`, `log20`; a number directly followed by a constant is one operand, so `sin 2pi` is sin(2π) = 0 (but `sin 2 * pi` is sin(2)×π) |
| Factorial | `5!`, up to `170!`; non-integers use the gamma function |
| Percent | `20% of 150` = 30, `150 + 20%` = 180, `150 - 20%` = 120, `20% off 150` = 120, `20%` = 0.2. `of` needs a percentage or a fraction on its left (`1/2 of 30`); `7 of 9` is not maths |
| Units | `5 km in miles`, `72 f to c`, `72° F to C`, `20 degrees celsius in fahrenheit`, `3 hours in minutes`, `1.5 gb in mb`, `100 km/h in mph`, `1 m² in sq ft`, `5 km + 300 m`, `10 km / 2 km`, `1/2 cup in ml`. Keywords: `in`, `to`, `as`, `->`, `→`. Length, mass, temperature, time, data, area, volume, speed |
| Currency | `100 usd in eur`, `€20 to gbp`, `$1,234.50 * 2`, `100 usd + 50 eur`, `100 usd in pounds`. Symbols, ISO codes and a few names (`dollars`, `euros`, `yen`, `quid`; `pounds` only as the target of a money conversion) |
| Forcing | A leading `=` forces maths mode (`=pi`); a trailing `=` is ignored (`2+2=`) |

### Rules worth knowing

- **Decimal accuracy.** Every value carries a `Decimal` alongside a `Double`
  for as long as each step can be done in decimal arithmetic (`+ - * /`,
  integer powers, `%`, `round/floor/ceil/abs`, factorial up to 33!, unit and
  currency conversion). So `0.1+0.2` is `0.3` and `19.99*3` is `59.97`, exactly.
  Functions and irrational constants drop to `Double`; whole-number results
  (`sqrt(16)`) rejoin the decimal path.
- **Display precision.** Exact decimals show in full (about 16 significant
  digits, at least 4 decimal places). Rounded results (`1/3`, `pi`, most
  conversions) show 10 significant digits. Below 1e-9 or from 1e21 (1e15 for
  `Double`-only values) the form is `1.5e21`, with at most 10 significant
  digits and fewer where the value holds fewer (`7.1e-319`). Currency shows
  the currency's minor units (`92.35 EUR`, `15,134 JPY`), except where that
  rounding would change the amount by more than 5%: then four significant
  digits are shown, so a non-zero amount is never displayed or copied as zero
  (`0.5 jpy in eur` is `0.003125 EUR`, `1 jpy in eur` is `0.00625 EUR`).
- **Cancellation.** Only rounding noise is swept to zero: a `Double`
  difference within 8 units in the last place of the larger operand
  (`sqrt(2)^2 - 2`, `sin(pi)`), or a difference of rounded decimals below
  1e-33 of the larger one (`1/3*3 - 1`). Small real differences stay
  (`1 - cos(0.000001)` is `5.000444503e-13`).
- **Which separator is the decimal point.** Both present: the last one
  (`1,234.5` and `1.234,5` both read as 1234.5 in any format). One kind, once:
  the format's decimal separator is a decimal point; the other is a thousands
  separator if exactly three digits follow (`1,234` is 1234 in an English
  format), otherwise a decimal point (`1,5` is 1.5; `0,125` is 0.125 because a
  group of `0` is never thousands). One kind, repeated:
  thousands separators (`1,234,567`). Anything else (`1.2.3.4`) is no answer.
- **Commas inside functions.** Functions of one argument (`sqrt`, `abs`,
  `floor`, `ceil`, `ln`, `log2`, `log10`, trig) read a comma exactly as it is
  read outside: `sqrt(1,000,000)` is 1,000. In `min`, `max`, `round` and
  `log`, where a comma can also separate arguments, the spacing decides:
  written without spaces, every comma separates (`max(1,2)` is 2,
  `max(100,200,300)` is 300, and `max(1,234)` is 234); once the list uses
  `, ` or `;` anywhere, a glued comma followed by exactly three digits is a
  thousands separator (`max(1,234, 5,678)` is 5,678, `round(1,234.567, 2)` is
  1,234.57). So `round(1,234.567)` alone has no answer; write
  `round(1234.567)`. In a comma-decimal format use `;` or a space after the
  comma: `max(1,5; 2)`, `max(1, 2)`; there `max(1,2)` reads as the single
  number 1.2.
- **`%`** is a percent sign unless an operand follows it: `150 + 20%` is 180,
  `10 % 3` is 1 (remainder, sign of the dividend).
- **`e`** is the constant unless glued to digits: `2e3` is 2000, and `2e` at the very end of
  the input (also `2e+`, `2e-`) is an exponent still being typed, so it has no answer: the
  number is left out and the rest of the input stands (`2+3*1e` is 5, partial). `2 e`, `2*e`
  and `2e` followed by anything else are 2×e.
- **A percentage of nothing yet** has no answer: `50% off` and `20% of` are on their way to
  `50% off 80`, and showing 0.5 for a keystroke would be a wrong answer flashing by.
- **`in`** after a bare number is inches only when no unit name follows:
  `5 in to cm`, `5 in in cm`, `5 in * 2`. In `5 km in mi` it is the keyword.
- **`m`** is metres, `min` minutes, `mi` miles, `mo` months, `ms` milliseconds.
  After a number a word is read as a unit before a function (`2 min` is two minutes).
- **Data units.** `kb mb gb tb` are decimal (1000); `kib mib gib tib` are binary
  (1024). `Mb`/`Gb`/`Kb` with exactly that capitalisation are bits; `mbit`, `gbit` too.
- **Temperature** converts with its offset (`32 f to c` is 0 °C); `c f k` are the units.
  `°`, `deg`, `degree(s)` directly before a temperature unit belong to it
  (`72° F`, `20 degrees celsius`); anywhere else they are degrees of angle
  (`sin(90°)`, `30 deg` = 0.5235987756 rad).
- **Volume** `gal qt pt cup fl oz tbsp tsp` are US customary. `ton` is the US
  short ton, `t`/`tonne` the metric one. Month and year are Gregorian averages.
- **Unit arithmetic** is deliberately small: add/subtract quantities of the same
  kind (result in the left unit; a plain number takes the other side's unit,
  so `5 km + 3` is 8 km), multiply or divide by a plain number, divide
  two quantities of the same kind to get a ratio. A plain number divided by a
  number with a unit is a fraction of that unit: `1/2 cup` is 0.5 cup,
  `3/4 in in mm` is 19.05 mm, `2 / 5 km` is 0.4 km. No compound units:
  `5 km * 2 km`, `5 km ^ 2`, `100 km / 2 h` and `1/(2 cup)` give no answer.
- **Remainder** needs a quotient the kit holds exactly (below 1e34 for
  decimals, 2^53 otherwise): `1e30 mod 7` is 1, `1e39 mod 7` has no answer.
- **Units beat currency codes** that spell the same word (`min`, `cup`, `ton`),
  before a number as well as after it.
- **Limits.** 256 characters and 24 levels of nesting in all (parentheses,
  function calls, chained `^`, stacked prefix currency symbols each count one;
  so 23 parentheses around a value). Beyond that, no answer. See "Stack use".

### The detector

`Calculator.looksLikeMath` is true when the query starts like an expression
(digit, `.`/`,`, sign, `(`, currency symbol, `π`, `√`, a function or constant
name, or a three-letter word followed by a digit, which may be a currency
code), contains a digit (or a constant together with an operator or function),
and every word in it is one the calculator knows (a three-letter word passes
as a possible currency code). Any character outside the calculator's alphabet
makes it false.

The detector is deliberately generous; what keeps ordinary typing from
showing a row is the detector together with `isTrivial`. `e-` (on the way to
"e-mail"), `pi-`, `max 3` and `round 2` pass the detector and evaluate, but
come back trivial, and `7 of 9` has no answer. `KeystrokeTests` types such
words one character at a time and checks that no prefix is a showable answer.

| Maths | Not maths |
|---|---|
| `2+2`, `5km in mi`, `sqrt 2`, `2pi`, `e^2`, `sin pi`, `€20 to gbp`, `=pi`, `2+`, `42` | `safari`, `v2`, `pi`, `e`, `sqrt`, `1password`, `3d printer`, `mp3`, `photoshop 2024`, `10:30`, `x^2`, `c++` |

It is a gate, not a verdict: `7zip`, `5 red` and `192.168.1.1` pass it and
`evaluate` then returns `nil`. A bare number or quantity (`42`, `3 d`) passes
and comes back with `isTrivial` set.

## Cost on the keystroke path

Measured by `BenchmarkTests` on this Mac (M4 Max, macOS 27.2, release build,
single thread; debug builds are roughly 4 to 10 times slower):

| Call | Time |
|---|---|
| `looksLikeMath("safari")` | about 40 ns |
| `looksLikeMath("5 km in miles")` | about 200 ns |
| `evaluate("safari")` | about 40 ns (rejected by the detector) |
| `evaluate("2+2")` | about 1.3 µs |
| `evaluate("1,234.5 * 3 + 20%")` | about 4.3 µs |
| `evaluate("5 km in miles")` | about 5.4 µs |
| `evaluate("100 usd in eur")` | about 3.5 µs plus the provider's calls |
| `evaluate` of the deepest accepted input (23 nested `max(` in sums and products, 235 characters) | about 30 µs |

The detector is written to avoid the heap (stack buffer, inline small strings);
that is by construction and consistent with the timings, not measured with an
allocation counter. An evaluation allocates a scalar array, a token array and a few short strings
(numbers, words, the two result strings). Against the 4 ms keystroke budget in
the spec this is noise, so no further allocation work was done.

## Stack use

The parser is recursive, and every thread except the main one has a 512 KB
stack on macOS (`Thread`, GCD workers, the Swift concurrency pool). Two
defences, both tested:

1. **A nesting limit of 24**, counted at every recursive descent
   (parentheses, function calls with or without parentheses, `^` exponents,
   prefix currency symbols). Sums and products are folded in one frame and
   the per-operator work is kept out of the recursive functions, so a level
   is cheap. Measured by `StackTests` for the deepest accepted input of each
   shape (heaviest: a function call inside a sum and a product at every level):

   | Build | Stack for the worst accepted input |
   |---|---|
   | debug | 248 KB |
   | release | 83 KB |

2. **A check of the stack actually left.** At every descent the parser
   compares its position with the thread's stack bounds
   (`pthread_get_stackaddr_np`) and gives no answer once fewer than 48 KB
   remain. So a caller that is itself deep, or a thread with a small stack,
   gets `nil` and not a crash; the 48 KB are what the arithmetic and the
   host's `RateProvider` calls made from the innermost frame can use.

## Verified by tests

`swift test`: 92 tests, all passing in debug and release.

- Operators, precedence, associativity, alternative glyphs, implicit multiplication.
- Decimal accuracy of money-style sums and absence of float noise.
- Number reading in four formats (`1,234.5`, `1.234,5`, space-grouped, apostrophe-grouped) plus Indian grouping, `NumberFormat(locale:)` for fixed locale identifiers (twelve of them must read their own display back; Arabic-script locales fall back to the standard format), display grouping, `plain`.
- Thousands separators inside function parentheses, the spacing rule for `min`/`max`/`round`/`log`, paren-less functions with an implicit product, glued digits after `log`.
- Scientific notation, constants, every listed function including domain errors, factorial limits.
- All four percent forms plus modulo disambiguation.
- Conversions in all eight unit kinds, `in`-as-inches, arithmetic with units, fractions of a unit, incompatible units, spaced and worded degrees before a temperature unit.
- Currency through a fake provider: symbols, codes, names, minor-unit rounding, amounts below a minor unit, `pounds` as sterling, unknown codes, no provider, a provider that returns `nil`, NaN, zero, negative or extreme rates (each with a definite expected outcome), and that the provider is only asked about three ASCII letters.
- Cancellation (noise swept, small real differences kept), remainder limits, small and subnormal values including that `plain` reads back as `value`.
- Partial input: dangling operators, unclosed parentheses, dangling conversions; inputs with nothing complete.
- Every character-by-character prefix of ten long expressions in all four formats (no crash, finite values), and, in `KeystrokeTests`, the exact display and shown/hidden state at every keystroke of four typical queries, plus ordinary words (`e-mail`, `pi-hole`, `max 3`, `7 of 9`) that must never produce a showable answer at any prefix.
- What is and is not trivial: constants, forced constants, identity function calls.
- Stack: measured stack use of the deepest accepted input in eight shapes (asserted under 384 KB in debug and release); the reviewer's crashing inputs and about 150 other hostile nestings run on a real 512 KB `Thread`, from a detached Swift concurrency task and from GCD workers, with the same answers as on the main thread; threads with 128, 96 and 80 KB stacks get no answer for deep input instead of overflowing, and still answer `2+2`.
- Detector accept and reject lists, and that `evaluate` never answers when the detector says no.
- Robustness: about 100 pathological inputs (10,000 open parentheses, 400-digit numbers, overflow, NUL, zero-width and bidi characters, full-width digits, emoji), 40,000 random strings built from the calculator's own vocabulary, 20,000 random Unicode strings, 5,000 random expressions checked against `Double` arithmetic, the length limit, and concurrent use from many threads. Every answer must be finite and free of "NaN"/"inf".
- A micro-benchmark that prints the figures above and asserts only a loose ceiling (1 ms per call, which a debug build under load still meets).
- `AdversarialReviewTests.swift` is the reviewer's file: 17 tests that failed before the fixes. One was corrected afterwards (the stack test unwrapped a measurement that the nesting limit now, rightly, prevents; its comment explains).

## Not verified

- **Real exchange rates.** Only `FixedRates` and stubs were used. The adapter
  that feeds cached daily rates in (and its freshness) is the host's job.
- **`Locale.current` on a real machine.** Tests inject formats and fixed locale
  identifiers. Arabic-script locales get the standard `1,234.5` format, and
  Arabic-script digits are simply not maths.
- **A host `RateProvider` that needs more than 48 KB of stack**, and stack use
  on other machines or compiler versions: the figures above are from this Mac
  and this toolchain. The stack check adapts; the 24-level limit does not.
- **How answers look and feel in the launcher**: whether hiding `isTrivial`
  results, the 10-digit precision and the `1.5e21` form are right in use. That
  needs a human at the keyboard. (The `2e` = 5.43… flash while typing `2e3` is
  gone: a number with its exponent still to come has no answer.)
- **Detector false positives against the real app and file corpus.** The
  reject list is hand-picked; it was not run over the real index names.
  Known remaining ones: `1 e` and `2 e` (2.718…, 5.436…: a number times the
  constant, also seen for one keystroke while typing `2 eur`), and `72°`
  (an angle until the `F` arrives).
- **Conversion factors** were entered from the standard definitions and
  spot-checked by the tests above, not audited unit by unit against a reference.
- **Benchmark figures** are from one run on one machine under light load.

## Known limitations

- No compound or derived units (`km*h`, `m/s^2`), no unit prefixes beyond those
  listed, no imperial (UK) gallons or pints, no dates or time-of-day arithmetic.
- `pi` or `e` alone is not treated as maths (type `=pi`); `sin pi` and `2pi` are.
- While a conversion target is still being typed, an unknown fragment of
  exactly three letters keeps the unconverted value (`5 km in mil`, because it
  could be a currency code); other unknown fragments (`5 km in kilom`) give no
  answer until the name is complete.
- After heavy cancellation between large `Double` values the digits shown are
  only as good as what survived: `1e14 + sqrt(2) - 1e14` shows `1.421875`,
  not 1.414213562. (It is no longer swept to 0.)
- `pounds` is sterling only as the target of a money conversion
  (`100 usd in pounds`); `100 pounds in usd` reads a mass and has no answer.
  Write `£100` or `100 gbp`.
- In `min`/`max`/`round`/`log`, `max(1,234)` is 234 and `round(1,234.567)`
  has no answer; the list must use `, ` or `;` for glued commas to group.
  While such a list is being typed the reading can change at the keystroke
  that adds the first `, `.
- In a comma-decimal format `max(1,2)` is the number 1.2 (see above).
- `abs(pi)`, `-pi` and `(pi)` are trivial (hidden) for the same reason `e-` is.
