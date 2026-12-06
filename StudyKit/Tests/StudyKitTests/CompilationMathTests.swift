import Foundation
import Testing
@testable import StudyKit

@Suite struct CompilationMathTests {
    private let url = URL(string: "https://example.org/math")!

    private func extract(_ html: String) throws -> QuestionExtractor.Result {
        let document = PaperDocument(html: html, url: url)
        return try document.extract(startID: document.blocks.first!.id, endID: document.blocks.last!.id).get()
    }

    @Test func mathMLPreservesConicFractionsSuperscriptsAndSubscripts() throws {
        let html = """
        <p>已知椭圆<math><mrow><mfrac><msup><mi>x</mi><mn>2</mn></msup><mn>4</mn></mfrac><mo>+</mo><mfrac><msup><mi>y</mi><mn>2</mn></msup><mn>9</mn></mfrac><mo>=</mo><mn>1</mn></mrow></math>，焦点为<math><msub><mi>F</mi><mn>1</mn></msub></math>，求离心率。</p>
        """
        let document = PaperDocument(html: html, url: url)
        #expect(document.blocks[0].text.contains(#"\frac{{x}^{2}}{4}"#))
        let result = try extract(html)
        #expect(result.content.contains(#"$\frac{{x}^{2}}{4}+\frac{{y}^{2}}{9}=1$"#))
        #expect(result.content.contains("${F}_{1}$"))
        #expect(!result.content.contains("x24"))
    }

    @Test func katexUsesOriginalAnnotationOnceInsteadOfFlattenedVisualDOM() throws {
        let result = try extract(#"<p>求<span class="katex"><span class="katex-mathml"><math><semantics><mrow><mi>x</mi><mn>2</mn></mrow><annotation encoding="application/x-tex">\frac{x^{2}}{4}</annotation></semantics></math></span><span class="katex-html">x24</span></span>的值。</p>"#)
        #expect(result.content == #"求$\frac{x^{2}}{4}$的值。"#)
    }

    @Test func texScriptsAndDataAttributesSurviveWithoutExecutableScripts() throws {
        let result = try extract(#"<p>已知<script type="math/tex">x^{2}+y^{2}=4</script>，求<span data-latex="\sqrt{3}">丢弃显示副本</span>。<script>alert('不要保留')</script></p>"#)
        #expect(result.content == #"已知$x^{2}+y^{2}=4$，求$\sqrt{3}$。"#)
        #expect(!result.content.contains("alert"))
    }

    @Test func boldAndStyledScriptNodesKeepTheirDirection() throws {
        let result = try extract("<p>已知<strong>x<sup>2</sup></strong>，求F<span style='vertical-align: sub'>1</span>和y<span style='vertical-align: super'>2</span>。</p>")
        #expect(result.content.contains("**x${}^{2}$**"))
        #expect(result.content.contains("F${}_{1}$"))
        #expect(result.content.contains("y${}^{2}$"))
    }

    @Test func mathMLRootsAndMatrixKeepStructure() throws {
        let result = try extract("<p>计算<math><msqrt><mn>5</mn></msqrt><mo>+</mo><mroot><mn>8</mn><mn>3</mn></mroot></math>与<math><mtable><mtr><mtd><mn>1</mn></mtd><mtd><mn>2</mn></mtd></mtr><mtr><mtd><mn>3</mn></mtd><mtd><mn>4</mn></mtd></mtr></mtable></math>。</p>")
        #expect(result.content.contains(#"$\sqrt{5}+\sqrt[3]{8}$"#))
        #expect(result.content.contains(#"\begin{matrix}1 & 2 \\ 3 & 4\end{matrix}"#))
    }

    private func edit(_ original: String, _ replacement: String, id: String = "Q.B1") -> JSONValue {
        ["block_id": .string(id), "original": .string(original), "replacement": .string(replacement)]
    }

    @Test func modelCanRepairFragmentedPowersAndConvertFractionsWithoutChangingProblem() throws {
        let original = "椭圆 x${}^{2}$/4+y${}^{2}$/9=1 的焦点为 F$_{1}$。"
        let result = try CompilationMathEdits.apply([
            edit("x${}^{2}$/4+y${}^{2}$/9=1", #"$\frac{x^{2}}{4}+\frac{y^{2}}{9}=1$"#),
            edit("F$_{1}$", "$F_{1}$"),
        ], blocks: ["Q.B1": original], selected: ["Q.B1"])
        #expect(result["Q.B1"] == #"椭圆 $\frac{x^{2}}{4}+\frac{y^{2}}{9}=1$ 的焦点为 $F_{1}$。"#)
    }

    @Test func formattingCannotChangeNumbersVariablesProseImagesOrCode() {
        let cases: [(String, String)] = [
            ("x²=4", "$x^{2}=9$"), ("x²=4", "$y^{2}=4$"),
            ("求 x² 的最大值", "求 $x^{2}$ 的最小值"),
            ("![](sa-image:0)", "$x^{2}$"),
            ("```\nx^2\n```", "$x^{2}$"),
        ]
        for (original, replacement) in cases {
            #expect(throws: CompilationQuestionReview.ParseError.self) {
                try CompilationMathEdits.apply([edit(original, replacement)], blocks: ["Q.B1": original], selected: ["Q.B1"])
            }
        }
    }

    @Test func editsMustTargetRetainedUniqueNonoverlappingFragments() {
        for (block, edits, selected) in [
            ("x²+x²", [edit("x²", "$x^{2}$")], Set(["Q.B1"])),
            ("x²=4", [edit("x²", "$x^{2}$"), edit("x²=4", "$x^{2}=4$")], Set(["Q.B1"])),
            ("x²", [edit("x²", "$x^{2}$")], Set<String>()),
            ("x²", [edit("x²", "$x^{2}$", id: "another")], Set(["Q.B1"])),
        ] {
            #expect(throws: CompilationQuestionReview.ParseError.self) {
                try CompilationMathEdits.apply(edits, blocks: ["Q.B1": block], selected: selected)
            }
        }
    }

    @Test func reviewAppliesFormattingToQuestionAndSiteAnswer() throws {
        let candidate = CompilationQuestionReview.Candidate(id: "Q", number: "1", content: "求 x²。", answer: "答案：x²=4。")
        let response: JSONValue = ["items": [[
            "id": "Q", "is_question": true, "question": ["Q.B1"], "answer": ["Q.B2"], "note": "已检查公式",
            "format_edits": .array([edit("x²", "$x^{2}$"), edit("x²=4", "$x^{2}=4$", id: "Q.B2")]),
        ]]]
        let result = try #require(CompilationQuestionReview.parse(response.jsonString, candidates: [candidate]).first)
        #expect(result.content == "求 $x^{2}$。")
        #expect(result.answer == "答案：$x^{2}=4$。")
    }
}
