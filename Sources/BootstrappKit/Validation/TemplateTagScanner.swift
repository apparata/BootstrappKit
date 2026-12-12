//
//  Copyright © 2026 Apparata AB. All rights reserved.
//

import Foundation
import TemplateKit

/// Finds the template tags in a string one by one, with their line numbers, so problems can
/// be reported where they are. TemplateKit's own errors only say that something failed.
internal struct TemplateTagScanner {

    struct ScannedTag {
        let tag: Tag
        let line: Int
    }

    struct Problem {
        let message: String
        let line: Int
    }

    /// What a string refers to: its variables, condition terms and loop sequences, the loops
    /// they are inside, and the files it imports.
    struct Reference {
        let path: [String]
        let line: Int
        let loopVariables: Set<String>
    }

    private(set) var tags: [ScannedTag] = []
    private(set) var problems: [Problem] = []
    private(set) var references: [Reference] = []
    private(set) var transformers: [(name: String, line: Int)] = []
    private(set) var imports: [(file: String, line: Int)] = []

    init(_ string: String, tagStart: String = "<{", tagEnd: String = "}>") {
        scanTags(in: string, tagStart: tagStart, tagEnd: tagEnd)
        checkStructure()
    }

    private mutating func scanTags(in string: String, tagStart: String, tagEnd: String) {
        var line = 1
        var position = string.startIndex
        while let start = string.range(of: tagStart, range: position..<string.endIndex) {
            line += string[position..<start.lowerBound].count(where: { $0 == "\n" })
            guard let end = string.range(of: tagEnd, range: start.upperBound..<string.endIndex) else {
                problems.append(Problem(message: "A tag is missing its closing \"\(tagEnd)\".", line: line))
                return
            }
            let inner = String(string[start.upperBound..<end.lowerBound])
            do {
                tags.append(ScannedTag(tag: try TagParser().parse(inner), line: line))
            } catch {
                let shown = inner.trimmingCharacters(in: .whitespacesAndNewlines)
                problems.append(Problem(message: "\"\(tagStart) \(shown.prefix(60)) \(tagEnd)\" isn't a valid tag.", line: line))
            }
            line += inner.count(where: { $0 == "\n" })
            position = end.upperBound
        }
    }

    /// Matches each `if` and `for` with its `end`, and collects references in loop scope.
    private mutating func checkStructure() {
        enum Block {
            case `if`(line: Int, hasElse: Bool)
            case `for`(variable: String, line: Int)
        }
        var stack: [Block] = []
        func loopVariables() -> Set<String> {
            Set(stack.compactMap { block in
                if case .for(let variable, _) = block { return variable }
                return nil
            })
        }

        for scanned in tags {
            let line = scanned.line
            switch scanned.tag {
            case .variable(let path, let transformers):
                references.append(Reference(path: path, line: line, loopVariables: loopVariables()))
                self.transformers += transformers.map { ($0, line) }
            case .if(let condition):
                for path in condition.referencedPaths {
                    references.append(Reference(path: path, line: line, loopVariables: loopVariables()))
                }
                stack.append(.if(line: line, hasElse: false))
            case .for(let variable, let sequence):
                references.append(Reference(path: sequence.components(separatedBy: "."), line: line, loopVariables: loopVariables()))
                stack.append(.for(variable: variable, line: line))
            case .else:
                guard case .if(let ifLine, let hasElse) = stack.last else {
                    problems.append(Problem(message: "\"else\" has no \"if\" to belong to.", line: line))
                    continue
                }
                if hasElse {
                    problems.append(Problem(message: "The \"if\" on line \(ifLine) has more than one \"else\".", line: line))
                }
                stack[stack.count - 1] = .if(line: ifLine, hasElse: true)
            case .end:
                if stack.popLast() == nil {
                    problems.append(Problem(message: "\"end\" has no \"if\" or \"for\" to close.", line: line))
                }
            case .import(let file):
                imports.append((file, line))
            }
        }
        for block in stack {
            switch block {
            case .if(let line, _):
                problems.append(Problem(message: "This \"if\" has no \"end\".", line: line))
            case .for(_, let line):
                problems.append(Problem(message: "This \"for\" has no \"end\".", line: line))
            }
        }
    }
}

extension ConditionalExpression {

    /// The variable paths the condition reads.
    var referencedPaths: [[String]] {
        switch self {
        case .or(let expressions), .and(let expressions):
            return expressions.flatMap(\.referencedPaths)
        case .not(let expression):
            return expression.referencedPaths
        case .terminal(let path), .terminalCompareToString(let path, _, _):
            return [path]
        }
    }
}
