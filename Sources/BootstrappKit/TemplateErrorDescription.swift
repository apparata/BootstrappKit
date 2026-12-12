//
//  Copyright © 2026 Apparata AB. All rights reserved.
//

import Foundation
import TemplateKit

/// Readable messages for TemplateKit's errors, which carry no descriptions of their own.
internal enum TemplateErrorDescription {

    static func describe(_ error: Error) -> String {
        switch error {
        case TemplateError.invalidPath(let path):
            return "\"\(path.joined(separator: "."))\" has no value: it is not a parameter, substitution or loop variable, or it is an empty string parameter."
        case TemplateError.invalidDictionary:
            return "A value used with dot notation is not a dictionary."
        case TemplateError.unsupportedValueType(let value):
            return "Unsupported value type: \(type(of: value))."
        case is Lexer.Error:
            return "A tag is missing its closing \"}>\"."
        case is TagParser.Error:
            return "A tag can't be parsed."
        case Parser.Error.unbalancedIfOrFor:
            return "An \"if\" or \"for\" has no matching \"end\", or an \"end\" or \"else\" has nothing to close."
        case Parser.Error.unexpectedToken:
            return "Unexpected tag."
        case is ConditionLexer.Error, is ConditionParser.Error:
            return "A condition can't be parsed."
        default:
            return error.localizedDescription
        }
    }
}
