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
| `NumberFormat` | Decimal separator (`.` or `,`) and grouping separator, for reading input and writing output. `init(decimalSeparator:groupingSeparator:)`, `init(locale:)`, `.standard` |
| `RateProvider` | Protocol the host implements: `isCurrency(_ code:) -> Bool`, `rate(from:to:) -> Decimal?`. Called synchronously on the keystroke path, so it must answer from memory |
| `FixedRates` | A `RateProvider` over a table the host supplies (`base` + units per base). Contains no rates of its own |

`evaluate` returns `nil` whenever there is nothing to show: not maths, invalid,
division by zero, a domain error (`sqrt(-1)`), overflow, incompatible units,
an unknown currency or a missing rate. No error is ever surfaced.

- `isPartial`: the input was incomplete and this is the value of the complete
  part. `2+3*` gives 5, `(3*4` gives 12, `max(1,` gives 1, `5 km in` gives 5 km.
  When nothing is complete (`(`, `sqrt(`, `-`) the result is `nil`.
- `isTrivial`: nothing was computed; the answer is just the number or quantity
  typed (`42`, `5 km`, `2+`). The host should normally hide these.
- `plain` uses the format's decimal separator, so a German user copies `0,3`.
- `value` is the unrounded number (for an exact decimal result, the nearest
  `Double` to it: `0.1+0.2` gives exactly `0.3`); `display` is rounded for reading.

## What it understands

| | Examples |
|---|---|
| Operators | `+ - * / ^ %`, also `× ÷ − · **`, `mod`; parentheses; unary minus; `^` is right-associative and binds tighter than unary minus (`-2^2` is -4) |
| Implicit multiplication | `2(3+4)`, `2pi`, `(1+2)(3+4)`, `2 sqrt 16` |
| Numbers | `1,234.5`, `1.234,5`, `.5`, `2e3`, `1.5e-3`; with a space- or apostrophe-grouping format also `1 234,5` and `1'234.5` |
| Constants | `pi` (`π`), `e` |
| Functions | `sqrt` (`√`), `sin cos tan asin acos atan` (radians; `sin(90°)` and `sin(30 deg)` work), `ln`, `log` (base 10; `log(x, base)`), `log10`, `log2`, `abs`, `round` (`round(x, places)`), `floor`, `ceil`, `min`, `max` (any number of arguments). Parentheses are optional for one argument: `sqrt 2`, `sqrt2` |
| Factorial | `5!`, up to `170!`; non-integers use the gamma function |
| Percent | `20% of 150` = 30, `150 + 20%` = 180, `150 - 20%` = 120, `20% off 150` = 120, `20%` = 0.2 |
| Units | `5 km in miles`, `72 f to c`, `3 hours in minutes`, `1.5 gb in mb`, `100 km/h in mph`, `1 m² in sq ft`, `5 km + 300 m`, `10 km / 2 km`. Keywords: `in`, `to`, `as`, `->`, `→`. Length, mass, temperature, time, data, area, volume, speed |
| Currency | `100 usd in eur`, `€20 to gbp`, `$1,234.50 * 2`, `100 usd + 50 eur`. Symbols, ISO codes and a few names (`dollars`, `euros`, `yen`) |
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
  `Double`-only values) the form is `1.5e21`. Currency shows the currency's
  minor units (`92.35 EUR`, `15,134 JPY`). Cancellation noise is swept to zero
  (`sqrt(2)^2 - 2`, `1/3*3 - 1`, `sin(pi)` are all `0`).
- **Which separator is the decimal point.** Both present: the last one
  (`1,234.5` and `1.234,5` both read as 1234.5 in any format). One kind, once:
  the format's decimal separator is a decimal point; the other is a thousands
  separator if exactly three digits follow (`1,234` is 1234 in an English
  format), otherwise a decimal point (`1,5` is 1.5; `0,125` is 0.125 because a
  group of `0` is never thousands). One kind, repeated:
  thousands separators (`1,234,567`). Anything else (`1.2.3.4`) is no answer.
- **Commas inside functions** separate arguments: `max(1,234)` is 234. In a
  comma-decimal format use `;` or a space after the comma: `max(1,5; 2)`,
  `max(1, 2)`; there `max(1,2)` reads as the single number 1.2.
- **`%`** is a percent sign unless an operand follows it: `150 + 20%` is 180,
  `10 % 3` is 1 (remainder, sign of the dividend).
- **`e`** is the constant unless glued between digits: `2e3` is 2000, `2e` is 2×e.
- **`in`** after a bare number is inches only when no unit name follows:
  `5 in to cm`, `5 in in cm`, `5 in * 2`. In `5 km in mi` it is the keyword.
- **`m`** is metres, `min` minutes, `mi` miles, `mo` months, `ms` milliseconds.
  After a number a word is read as a unit before a function (`2 min` is two minutes).
- **Data units.** `kb mb gb tb` are decimal (1000); `kib mib gib tib` are binary
  (1024). `Mb`/`Gb`/`Kb` with exactly that capitalisation are bits; `mbit`, `gbit` too.
- **Temperature** converts with its offset (`32 f to c` is 0 °C); `c f k` are the units.
- **Volume** `gal qt pt cup fl oz tbsp tsp` are US customary. `ton` is the US
  short ton, `t`/`tonne` the metric one. Month and year are Gregorian averages.
- **Unit arithmetic** is deliberately small: add/subtract quantities of the same
  kind (result in the left unit; a plain number takes the other side's unit,
  so `5 km + 3` is 8 km), multiply or divide by a plain number, divide
  two quantities of the same kind to get a ratio. No compound units: `5 km * 2 km`,
  `5 km ^ 2` and `2 / 5 km` give no answer.
- **Units beat currency codes** that spell the same word (`min`, `cup`, `ton`).
- **Limits.** 256 characters, 48 nested parentheses; beyond that, no answer.

### The detector

`Calculator.looksLikeMath` is true when the query starts like an expression
(digit, `.`/`,`, sign, `(`, currency symbol, `π`, `√`, a function or constant
name, or a three-letter word followed by a digit, which may be a currency
code), contains a digit (or a constant together with an operator or function),
and every word in it is one the calculator knows (a three-letter word passes
as a possible currency code). Any character outside the calculator's alphabet
makes it false.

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
| `evaluate("1,234.5 * 3 + 20%")` | about 4.5 µs |
| `evaluate("5 km in miles")` | about 5.4 µs |
| `evaluate("100 usd in eur")` | about 3.5 µs plus the provider's two calls |

The detector is written to avoid the heap (stack buffer, inline small strings);
that is by construction and consistent with the timings, not measured with an
allocation counter. An evaluation allocates a scalar array, a token array and a few short strings
(numbers, words, the two result strings). Against the 4 ms keystroke budget in
the spec this is noise, so no further allocation work was done.

## Verified by tests

`swift test`: 53 tests, all passing in debug and release.

- Operators, precedence, associativity, alternative glyphs, implicit multiplication.
- Decimal accuracy of money-style sums and absence of float noise.
- Number reading in four formats (`1,234.5`, `1.234,5`, space-grouped, apostrophe-grouped), `NumberFormat(locale:)` for fixed locale identifiers, display grouping, `plain`.
- Scientific notation, constants, every listed function including domain errors, factorial limits.
- All four percent forms plus modulo disambiguation.
- Conversions in all eight unit kinds, `in`-as-inches, arithmetic with units, incompatible units.
- Currency through a fake provider: symbols, codes, names, minor-unit rounding, unknown codes, no provider, and a provider that returns `nil`, NaN, zero, negative or extreme rates.
- Partial input: dangling operators, unclosed parentheses, dangling conversions; inputs with nothing complete.
- Every character-by-character prefix of ten long expressions in all four formats.
- Detector accept and reject lists, and that `evaluate` never answers when the detector says no.
- Robustness: about 100 pathological inputs (10,000 open parentheses, 400-digit numbers, overflow, NUL, zero-width and bidi characters, full-width digits, emoji), 40,000 random strings built from the calculator's own vocabulary, 20,000 random Unicode strings, 5,000 random expressions checked against `Double` arithmetic, the length limit, and concurrent use from many threads. Every answer must be finite and free of "NaN"/"inf".
- A micro-benchmark that prints the figures above and asserts only a very loose ceiling.

## Not verified

- **Real exchange rates.** Only `FixedRates` and stubs were used. The adapter
  that feeds cached daily rates in (and its freshness) is the host's job.
- **`Locale.current` on a real machine.** Tests inject formats and fixed locale
  identifiers; locales whose separators are neither of the four tested shapes
  (for example Arabic-script digits and separators) are not handled: such
  digits are simply not maths.
- **How answers look and feel in the launcher**: whether hiding `isTrivial`
  results, the 10-digit precision, the `1.5e21` form, or the brief `2e` = 5.43…
  flash while typing `2e3` are right in use. That needs a human at the keyboard.
- **Detector false positives against the real app and file corpus.** The
  reject list is hand-picked; it was not run over the real index names.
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
- Decimal results that had to round (after a non-terminating division) are
  rounded to 25 decimal places before display, so a genuine result smaller
  than 1e-25 that came through such a division shows as 0.
- In a comma-decimal format `max(1,2)` is the number 1.2 (see above).
