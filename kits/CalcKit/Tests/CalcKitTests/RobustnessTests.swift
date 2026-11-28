import XCTest
import CalcKit

final class RobustnessTests: XCTestCase {
    private func assertSane(_ r: CalcResult?, _ q: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let r else { return }
        XCTAssertTrue(r.value.isFinite, "non-finite value for [\(q)]", file: file, line: line)
        XCTAssertFalse(r.display.isEmpty, "empty display for [\(q)]", file: file, line: line)
        XCTAssertFalse(r.plain.isEmpty, "empty plain for [\(q)]", file: file, line: line)
        XCTAssertFalse(r.display.lowercased().contains("nan"), "NaN shown for [\(q)]", file: file, line: line)
        XCTAssertFalse(r.display.lowercased().contains("inf"), "inf shown for [\(q)]", file: file, line: line)
        if let d = r.decimalValue { XCTAssertFalse(d.isNaN, "NaN decimal for [\(q)]", file: file, line: line) }
    }

    func testPathologicalInputs() {
        let inputs: [String] = [
            String(repeating: "(", count: 10_000), String(repeating: "(", count: 300) + "1",
            String(repeating: "(", count: 40) + "1" + String(repeating: ")", count: 40),
            String(repeating: "(", count: 60) + "1" + String(repeating: ")", count: 60),
            String(repeating: "-", count: 250) + "1", String(repeating: "9", count: 400),
            String(repeating: "9", count: 200), "0." + String(repeating: "0", count: 200) + "1",
            "1" + String(repeating: "^2", count: 100), "2" + String(repeating: "^2", count: 100),
            String(repeating: "sqrt ", count: 50) + "2", String(repeating: "sin(", count: 45) + "1",
            String(repeating: "1+", count: 120) + "1", String(repeating: "2*", count: 127) + "2",
            String(repeating: "$", count: 200) + "1", String(repeating: "!", count: 200),
            "5" + String(repeating: "!", count: 100), "1" + String(repeating: "%", count: 100),
            String(repeating: "1,", count: 100), String(repeating: ".", count: 200), "1e", "1e+", "1e-",
            "1e400", "1e-400", "1e4000000000", "9e9999", "170!", "170.5!", "1e308*10", "-1e308*10",
            "1e308+1e308", "2^1024", "2^-1100", "(-2)^0.5", "0/0", "0^0", "0!", "00000", "1/3!",
            "\0", "2+\02", "2+2\u{200B}", "\u{202E}2+2", "٢+٢", "２＋２", "2\u{0301}+2", "🧮", "2+2🧮",
            "1 km in " + String(repeating: "k", count: 300), String(repeating: "km ", count: 80),
            "5 in in in in in in cm", "in in in", "5 to to", "5 as as m", "of of", "5 off", "off 5",
            "max(" + String(repeating: "1,", count: 120) + "1)", "max(;;;)", "min()", "round(1,99)",
            "round(1.5, -1)", "round(1.5, 1e9)", "log(-1, -1)", "sqrt(1e308)^2", "tan(1e300)",
            "1e60*1e60", "1e-60*1e-60", "1e59*10", "0.1^200", "10^-300", "1.0000000000000000000000000000000000000001",
            "123456789012345678901234567890123456789012345678901234567890", "1/0.0000000000000000000000001",
            "99999999999999999999999999999999999999 + 1", "1 kib in gbit", "1e300 km in nm", "1e-300 nm in km",
            "5 °", "°", "5 °c °f", "µ", "5 µ", "5 m²²", "5 m2 2", "5 km/", "5 km/h/h", "5 /h",
            "€€5", "5€€", "€5€", "$ 5", "5 $ in", "usd", "usd usd", "usd 5 5", "100 usd in usd usd",
        ]
        for calc in [en, de, fr, ch] {
            for q in inputs {
                assertSane(calc.evaluate(q), q)
                _ = Calculator.looksLikeMath(q)
            }
        }
        XCTAssertNil(en.evaluate(String(repeating: "(", count: 300) + "1"))
        XCTAssertNil(en.evaluate(String(repeating: "9", count: 400)))
        // Nesting limit: 24 levels in all (23 parentheses around a value).
        XCTAssertEqual(en.evaluate(String(repeating: "(", count: 23) + "1+1" + String(repeating: ")", count: 23))?.display, "2")
        XCTAssertNil(en.evaluate(String(repeating: "(", count: 24) + "1+1" + String(repeating: ")", count: 24)))
        XCTAssertNil(en.evaluate(String(repeating: "(", count: 40) + "1+1" + String(repeating: ")", count: 40)))
        XCTAssertEqual(en.evaluate(String(repeating: "√", count: 23) + "1")?.display, "1")
        XCTAssertNil(en.evaluate(String(repeating: "√", count: 250) + "2"))
        XCTAssertNil(en.evaluate(String(repeating: "sqrt ", count: 50) + "2"))
        XCTAssertNil(en.evaluate(String(repeating: "$", count: 200) + "1"))
        XCTAssertNil(en.evaluate("2" + String(repeating: "^2", count: 100)))
        XCTAssertEqual(en.evaluate("1" + String(repeating: "^1", count: 23))?.display, "1")
        XCTAssertEqual(en.evaluate(String(repeating: "-", count: 250) + "1+3")?.display, "4")
        XCTAssertEqual(en.evaluate(String(repeating: "1+", count: 120) + "1")?.display, "121")
    }

    /// Random strings built from the calculator's own vocabulary plus junk.
    func testFuzzNeverCrashesOrShowsGarbage() {
        let pieces: [String] = [
            "0", "1", "2", "3", "7", "9", "10", "150", "1234", "0.5", ".5", "1,234.5", "1.234,5", "1e3", "2e-3", "1e999",
            "999999999999999999999", "+", "-", "*", "/", "^", "%", "!", "(", ")", ",", ";", ".", " ", " ", " ", "=",
            "×", "÷", "−", "**", "->", "→", "°", "²", "³", "√", "π", "€", "$", "£", "¥",
            "pi", "e", "sqrt", "sin", "cos", "tan", "asin", "acos", "atan", "ln", "log", "log2", "log10", "abs",
            "round", "floor", "ceil", "min", "max", "in", "to", "as", "of", "off", "mod", "deg",
            "km", "mi", "m", "cm", "ft", "kg", "lb", "f", "c", "k", "h", "min", "s", "gb", "mb", "Mb", "m2", "sq", "cubic",
            "fl", "oz", "km/h", "mph", "l", "gal", "usd", "eur", "gbp", "jpy", "xyz", "dollars", "nautical", "miles",
            "v", "x", "foo", "é", "😀", "\u{0}", "'", "\u{2019}", "\u{202F}", "\u{A0}", "\t", "_", "#", "1'234", "1 234",
        ]
        var rng = SplitMix64(state: 0xC0FFEE)
        let calcs = [en, de, fr, ch, Calculator()]
        var answered = 0
        for iteration in 0..<40_000 {
            var q = ""
            for _ in 0..<Int.random(in: 1...14, using: &rng) {
                q += pieces[Int.random(in: 0..<pieces.count, using: &rng)]
            }
            let calc = calcs[iteration % calcs.count]
            let looks = Calculator.looksLikeMath(q)
            let r = calc.evaluate(q)
            if r != nil {
                answered += 1
                XCTAssertTrue(looks, "answered without the detector agreeing: [\(q)]")
            }
            assertSane(r, q)
        }
        // The generator must actually reach the evaluator, or the test proves nothing.
        XCTAssertGreaterThan(answered, 500)
    }

    /// Random bytes and scalars, valid or not as text.
    func testFuzzArbitraryUnicode() {
        var rng = SplitMix64(state: 42)
        for _ in 0..<20_000 {
            var scalars = String.UnicodeScalarView()
            for _ in 0..<Int.random(in: 0...24, using: &rng) {
                let v: UInt32
                switch Int.random(in: 0..<4, using: &rng) {
                case 0: v = UInt32.random(in: 0x20...0x7E, using: &rng)
                case 1: v = UInt32.random(in: 0...0xFF, using: &rng)
                case 2: v = UInt32.random(in: 0x2000...0x22FF, using: &rng)
                default: v = UInt32.random(in: 0...0x1FFFF, using: &rng)
                }
                if let s = Unicode.Scalar(v) { scalars.append(s) }
            }
            let q = String(scalars)
            assertSane(en.evaluate(q), q)
            assertSane(fr.evaluate(q), q)
        }
    }

    /// Random well-formed arithmetic agrees with Double arithmetic.
    func testRandomArithmeticMatchesReference() {
        var rng = SplitMix64(state: 7)
        for _ in 0..<5_000 {
            let a = Int.random(in: -999...999, using: &rng)
            let b = Int.random(in: 1...999, using: &rng)
            let c = Int.random(in: 1...99, using: &rng)
            let q = "(\(a) + \(b)) * \(c) - \(a) / \(b)"
            let want = Double(a + b) * Double(c) - Double(a) / Double(b)
            guard let r = en.evaluate(q) else { return XCTFail("no answer for \(q)") }
            XCTAssertEqual(r.value, want, accuracy: max(1e-9, abs(want) * 1e-12), q)
        }
    }

    func testInputLengthLimit() {
        let long = String(repeating: "1+", count: 127) + "1"   // 255 characters
        XCTAssertEqual(en.evaluate(long)?.display, "128")
        XCTAssertNil(en.evaluate(long + "+1"))                 // 257 characters: over the limit
        XCTAssertFalse(Calculator.looksLikeMath(String(repeating: "1", count: 5_000)))
    }

    func testConcurrentUseIsSafe() {
        // The last three nest to the limit: GCD workers have 512 KB stacks.
        let queries = ["2+2", "5 km in mi", "100 usd in eur", "sqrt(2)^2", "1,234.5*2", "20% of 150", "(3*",
                       String(repeating: "1+1*max(2,", count: 23) + "usd 5",
                       String(repeating: "(", count: 23) + "1+1" + String(repeating: ")", count: 23),
                       String(repeating: "√", count: 250) + "usd 5"]
        let expected = queries.map { en.evaluate($0)?.display }
        DispatchQueue.concurrentPerform(iterations: 2_000) { i in
            let k = i % queries.count
            XCTAssertEqual(en.evaluate(queries[k])?.display, expected[k])
        }
    }
}
