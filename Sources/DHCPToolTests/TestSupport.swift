import Foundation

struct TestCase {
    let name: String
    let run: () async throws -> Void
}

enum TestFailure: Error, CustomStringConvertible {
    case failed(String)

    var description: String {
        switch self {
        case .failed(let message):
            return message
        }
    }
}

func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    guard condition() else {
        throw TestFailure.failed(message)
    }
}

func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String? = nil) throws {
    guard actual == expected else {
        throw TestFailure.failed(message ?? "Expected \(expected), got \(actual)")
    }
}

func expectThrows<E: Error & Equatable>(_ expectedError: E, _ operation: () throws -> Void) throws {
    do {
        try operation()
    } catch let error as E {
        try expectEqual(error, expectedError)
        return
    } catch {
        throw TestFailure.failed("Expected \(expectedError), got \(error)")
    }
    throw TestFailure.failed("Expected \(expectedError), but no error was thrown")
}

