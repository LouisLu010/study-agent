import Foundation

/// 模型只提交原文中唯一可定位的数学片段；不允许借排版改写条件、删图或换数字。
enum CompilationMathEdits {
    static func apply(_ edits: [JSONValue], blocks: [String: String], selected: Set<String>) throws -> [String: String] {
        var result: [String: String] = [:]
        var occupied: [String: [NSRange]] = [:]
        var pending: [String: [(NSRange, String)]] = [:]
        guard edits.count <= 80 else { throw error("公式格式修正过多，请分批检查。") }
        for edit in edits {
            guard let fields = edit.objectValue, Set(fields.keys) == ["block_id", "original", "replacement"],
                  let id = fields["block_id"]?.stringValue, selected.contains(id), let block = blocks[id],
                  let original = fields["original"]?.stringValue, !original.isEmpty, original.count <= 4000,
                  let replacement = fields["replacement"]?.stringValue, !replacement.isEmpty, replacement.count <= 8000,
                  original != replacement, block.components(separatedBy: original).count == 2
            else { throw error("公式修正必须准确对应保留内容中唯一的原文片段。") }
            guard !block.contains("```"), !block.contains("~~~"),
                  !original.contains("`"), !replacement.contains("`"),
                  ![original, replacement].contains(where: { $0.contains("sa-") || $0.contains("](") || $0.contains("http") || $0.contains("<img") || $0.contains("<script") }),
                  replacement.contains("$"), visibleTokens(original) == visibleTokens(replacement),
                  original.contains(where: { $0.isASCII && ($0.isLetter || $0.isNumber) })
            else { throw error("公式修正改变了原题文字、变量、数值或受保护内容，请重新检查。") }
            let range = (block as NSString).range(of: original)
            guard !(occupied[id] ?? []).contains(where: { NSIntersectionRange($0, range).length > 0 })
            else { throw error("公式修正片段相互重叠，请重新检查。") }
            occupied[id, default: []].append(range)
            pending[id, default: []].append((range, replacement))
        }
        for (id, changes) in pending {
            let value = NSMutableString(string: blocks[id]!)
            for (range, replacement) in changes.sorted(by: { $0.0.location > $1.0.location }) {
                value.replaceCharacters(in: range, with: replacement)
            }
            result[id] = value as String
        }
        return result
    }

    /// 比较可见符号顺序，忽略分数线、分组括号和上下标的表示方式。
    private static func visibleTokens(_ text: String) -> String {
        var value = text
        for (source, target) in [("²", "2"), ("³", "3"), ("₁", "1"), ("₂", "2"), ("₀", "0"), ("−", "-"), ("\\times", "×"), ("\\cdot", "·"), ("\\sqrt", "√"), ("\\pi", "π"), ("\\alpha", "α"), ("\\beta", "β"), ("\\theta", "θ"), ("\\leq", "≤"), ("\\geq", "≥"), ("\\neq", "≠")] {
            value = value.replacingOccurrences(of: source, with: target)
        }
        value = value.replacingOccurrences(of: #"\\(?:dfrac|tfrac|frac|left|right|mathrm|mathbf|mathit|text|displaystyle)\b"#, with: "", options: .regularExpression)
        return String(value.filter { !$0.isWhitespace && !#"$\{}^_()/"#.contains($0) })
    }

    private static func error(_ message: String) -> CompilationQuestionReview.ParseError { .init(message: message) }
}
