import Foundation

/// 保留网页公式的语义结构，不能把 MathML 的上下标、分子分母直接拼成普通文字。
enum WebMath {
    static func markdown(_ node: HTMLNode) -> String? {
        guard let tag = node.tag else { return nil }
        let classes = Set(node.className.split(separator: " ").map(String.init))
        let wrapper = tag == "math" || tag == "mjx-container" || classes.contains("katex")
            || classes.contains("katex-display") || classes.contains("MathJax")
        var tex = node.attributes["data-latex"] ?? node.attributes["data-tex"]
        if tag == "script", node.attributes["type"]?.hasPrefix("math/tex") == true { tex = node.text }
        if wrapper, tex == nil {
            tex = node.descendants().first {
                $0.tag == "annotation" && ["application/x-tex", "application/x-latex"].contains($0.attributes["encoding"]?.lowercased() ?? "")
            }?.text
            if tex == nil, let math = node.descendants().first(where: { $0.tag == "math" }) { tex = latex(math) }
        }
        guard var value = tex?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        let display = node.attributes["display"] == "block" || classes.contains("katex-display")
            || node.attributes["type"]?.contains("mode=display") == true
        for (open, close) in [("$$", "$$"), (#"\["#, #"\]"#), (#"\("#, #"\)"#), ("$", "$")] {
            if value.hasPrefix(open), value.hasSuffix(close), value.count >= open.count + close.count {
                value = String(value.dropFirst(open.count).dropLast(close.count))
                break
            }
        }
        return display ? "\n\n$$\n\(value)\n$$\n\n" : "$\(value)$"
    }

    private static func latex(_ node: HTMLNode) -> String? {
        if let text = node.textValue { return tokens(text) }
        guard let tag = node.tag else { return nil }
        let children = node.children.filter { $0.tag != nil || !($0.textValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        func parts() -> [String]? {
            let values = children.compactMap(latex)
            return values.count == children.count ? values : nil
        }
        switch tag {
        case "math", "mrow", "mstyle", "mpadded", "mtd", "mi", "mn", "mo":
            return parts()?.joined()
        case "semantics":
            return children.first(where: { $0.tag != "annotation" && $0.tag != "annotation-xml" }).flatMap(latex)
        case "msup", "msub", "mfrac", "mroot", "mover", "munder":
            guard let p = parts(), p.count == 2 else { return nil }
            switch tag {
            case "msup": return "{\(p[0])}^{\(p[1])}"
            case "msub": return "{\(p[0])}_{\(p[1])}"
            case "mfrac": return "\\frac{\(p[0])}{\(p[1])}"
            case "mroot": return "\\sqrt[\(p[1])]{\(p[0])}"
            case "mover": return "\\overset{\(p[1])}{\(p[0])}"
            default: return "\\underset{\(p[1])}{\(p[0])}"
            }
        case "msubsup", "munderover":
            guard let p = parts(), p.count == 3 else { return nil }
            return "{\(p[0])}_{\(p[1])}^{\(p[2])}"
        case "msqrt": return parts().map { "\\sqrt{\($0.joined())}" }
        case "mfenced":
            guard let p = parts() else { return nil }
            let open = node.attributes["open"] ?? "("
            let close = node.attributes["close"] ?? ")"
            return tokens(open) + p.joined(separator: node.attributes["separators"] ?? ",") + tokens(close)
        case "mtable": return parts().map { "\\begin{matrix}" + $0.joined(separator: #" \\ "#) + "\\end{matrix}" }
        case "mtr": return parts()?.joined(separator: " & ")
        case "mtext": return "\\text{\(node.text.replacingOccurrences(of: "{", with: #"\{"#).replacingOccurrences(of: "}", with: #"\}"#))}"
        case "mspace", "mphantom": return " "
        default: return nil
        }
    }

    private static func tokens(_ text: String) -> String {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for (source, target) in [("−", "-"), ("×", #"\times "#), ("÷", #"\div "#), ("≤", #"\le "#), ("≥", #"\ge "#), ("≠", #"\ne "#), ("∞", #"\infty "#), ("\u{2061}", ""), ("\u{2062}", ""), ("\u{2063}", ",")] {
            value = value.replacingOccurrences(of: source, with: target)
        }
        return value
    }
}
