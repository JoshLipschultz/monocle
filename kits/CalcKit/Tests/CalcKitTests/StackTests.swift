import XCTest
import CalcKit

private final class ThreadResult<T>: @unchecked Sendable {
    var value: T?
}

/// The parser is recursive, and every thread but the main one has a 512 KB
/// stack on macOS. These tests pin the two defences: a nesting limit sized
/// from measured frame sizes, and a check of the stack actually left.
final class StackTests: XCTestCase {
    private static let limit = 24  // Parser.maxDepth
    private static let secondaryThreadStack = 512 * 1024

    /// The heaviest shape per nesting level, found by measuring each one:
    /// a function call with parentheses inside a sum and a product.
    private static func deepest(_ unit: String, levels: Int = limit - 1) -> String {
        String(repeating: unit, count: levels) + "usd 5"
    }

    private static let shapes: [(name: String, unit: String)] = [
        ("parentheses", "("), ("sum and product", "1+1*("), ("function call", "1+1*√("),
        ("max with arguments", "1+1*max(2,"), ("paren-less function", "√"), ("power", "2^"),
        ("prefix currency", "$"), ("paren-less function with constant", "sin 2pi^"),
    ]

    /// Measured, not assumed: the deepest input the parser accepts in each
    /// shape, with headroom (384 KB of the 512 KB) asserted in debug too.
    func testDeepestAcceptedInputsFitASecondaryThreadStack() throws {
        #if DEBUG
        let build = "debug"
        #else
        let build = "release"
        #endif
        var worst = 0
        for (name, unit) in StackTests.shapes {
            var reached = 0
            for levels in [StackTests.limit - 1, StackTests.limit / 2 - 1, 5] {
                let query = StackTests.deepest(unit, levels: levels)
                guard query.unicodeScalars.count <= 256, let bytes = parserStackBytes(for: query) else { continue }
                reached = max(reached, bytes)
            }
            XCTAssertGreaterThan(reached, 0, "\(name): probe never reached")
            print("STACK [\(build)] \(name): \(reached / 1024) KB")
            worst = max(worst, reached)
            XCTAssertLessThan(reached, 384 * 1024, "\(name) needs \(reached / 1024) KB")
        }
        print("STACK [\(build)] worst case: \(worst / 1024) KB of \(StackTests.secondaryThreadStack / 1024) KB")
        // One level more is refused in every shape.
        for (name, unit) in StackTests.shapes {
            let query = StackTests.deepest(unit, levels: StackTests.limit)
            XCTAssertNil(parserStackBytes(for: query), "\(name): nesting limit not applied")
            XCTAssertNil(en.evaluate(query), name)
        }
    }

    /// Runs `body` on a thread with the given stack and waits for it.
    private func onThread<T: Sendable>(stack: Int, _ body: @escaping @Sendable () -> T) -> T? {
        let box = ThreadResult<T>()
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            box.value = body()
            done.signal()
        }
        thread.stackSize = stack
        thread.start()
        done.wait()
        return box.value
    }

    private static let hostile: [String] = {
        var list: [String] = []
        for (_, unit) in shapes {
            for levels in [limit - 1, limit, 48, 250] {
                let piece = String(repeating: unit, count: levels)
                for tail in ["usd 5", "2", "1+1", ""] where (piece + tail).unicodeScalars.count <= 256 {
                    list.append(piece + tail)
                }
            }
        }
        list += [
            String(repeating: "(", count: 10_000), String(repeating: "√", count: 200) + "2",
            String(repeating: "sqrt ", count: 50) + "2", String(repeating: "sin(", count: 45) + "1",
            String(repeating: "ln ", count: 80) + "2", String(repeating: "-", count: 250) + "1",
            String(repeating: "$", count: 200) + "1", "2" + String(repeating: "^2", count: 100),
            String(repeating: "(", count: 40) + "1+1" + String(repeating: ")", count: 40),
            String(repeating: "max(1,", count: 40) + "1", String(repeating: "1+", count: 120) + "1",
            String(repeating: "2(", count: 100), String(repeating: "abs -", count: 50) + "1",
            String(repeating: "€(", count: 100) + "1", "5" + String(repeating: "!", count: 100),
        ]
        return list
    }()

    /// The reviewer's crash, run for real: hostile nesting on an actual
    /// 512 KB thread, with a rate provider in play. Reaching the end of
    /// this test is the assertion (an overflow kills the process).
    func testHostileNestingOnAReal512KBThread() {
        let answered = onThread(stack: StackTests.secondaryThreadStack) { () -> Int in
            var count = 0
            for calc in [en, de, fr, ch] {
                for query in StackTests.hostile where calc.evaluate(query) != nil { count += 1 }
            }
            return count
        }
        XCTAssertNotNil(answered)
        XCTAssertGreaterThan(answered ?? 0, 0, "no hostile input was evaluated at all")
        // Same answers as on the main thread: the stack check did not interfere.
        let onMain = [en, de, fr, ch].reduce(0) { n, calc in n + StackTests.hostile.filter { calc.evaluate($0) != nil }.count }
        XCTAssertEqual(answered, onMain)
    }

    /// With far less stack than the nesting limit needs, the parser notices
    /// and gives no answer instead of overflowing. Shallow input still works.
    func testAlmostNoStackGivesNoAnswerInsteadOfACrash() {
        for stack in [128 * 1024, 96 * 1024, 80 * 1024] {
            let shallow = onThread(stack: stack) { () -> String? in
                for query in StackTests.hostile { _ = en.evaluate(query) }
                return en.evaluate("2+2")?.display
            }
            XCTAssertEqual(shallow, "4", "\(stack / 1024) KB thread")
        }
    }

    /// Swift concurrency's pool threads and GCD workers are the threads a
    /// host will really call from.
    func testHostileNestingFromSwiftConcurrencyAndGCD() async {
        let fromTask = await Task.detached { StackTests.hostile.filter { en.evaluate($0) != nil }.count }.value
        XCTAssertGreaterThan(fromTask, 0)
        let queries = StackTests.hostile
        DispatchQueue.concurrentPerform(iterations: 64) { i in
            _ = de.evaluate(queries[i % queries.count])
            _ = en.evaluate(queries[(i * 7) % queries.count])
        }
    }
}
