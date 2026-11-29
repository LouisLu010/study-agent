import PDFKit
import StudyKit
import Testing
import UIKit
import WebKit
@testable import StudyAgent

@MainActor
@Suite(.serialized) struct CompilationPDFRenderingTests {
    private var document: CompilationPDF.Document {
        .init(title: "圆锥曲线排版回归", subtitle: "上标、下标和答案", includeAnswers: true, questions: [
            .init(label: "椭圆第 1 题", content: #"已知椭圆 $\frac{x^{2}}{9}+\frac{y^{2}}{4}=1$，求焦点 $F_{1}$、$F_{2}$。平方 $x^{2}$，下标 $x_{2}$。"#,
                  answer: #"$c=\sqrt{9-4}=\sqrt{5}$，所以焦点为 $(-\sqrt{5},0)$、$(\sqrt{5},0)$。"#, answerLabel: "AI 解析", group: ""),
        ])
    }

    @Test func webKitPrintKeepsPowersAboveBaselineAndSubscriptsBelow() async throws {
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 495, height: 842))
        let loader = CompilationPDF.PageLoader()
        webView.navigationDelegate = loader
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        window?.addSubview(webView)
        defer { webView.stopLoading(); webView.navigationDelegate = nil; webView.removeFromSuperview() }
        let url = try #require(Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "Renderer"))
        webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        try await loader.wait()
        let json = String(decoding: try JSONEncoder().encode(document), as: UTF8.self)
        _ = try await webView.callAsyncJavaScript("return await window.StudyRenderer.renderPrint(JSON.parse(doc))", arguments: ["doc": json], contentWorld: .page)
        let result = try await webView.evaluateJavaScript(#"""
        (() => {
          function positions(tex) {
            const root = [...document.querySelectorAll('.sa-math')].find(node => node.dataset.tex === tex);
            const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
            const positions = {}; let node;
            while (node = walker.nextNode()) {
              if (['x', '2'].includes(node.textContent)) {
                const range = document.createRange(); range.selectNodeContents(node);
                positions[node.textContent] = range.getBoundingClientRect().y;
              }
            }
            return positions;
          }
          const square = positions('x^{2}'), subscript = positions('x_{2}');
          return { square: square['2'] < square.x, subscript: subscript['2'] > subscript.x,
            errors: document.querySelectorAll('.katex-error').length,
            answers: document.querySelectorAll('.print-answer').length, fonts: document.fonts.status };
        })()
        """#) as? [String: Any]
        #expect(result?["square"] as? Bool == true)
        #expect(result?["subscript"] as? Bool == true)
        #expect(result?["errors"] as? Int == 0)
        #expect(result?["answers"] as? Int == 1)
        #expect(result?["fonts"] as? String == "loaded")
    }

    @Test func actualPDFContainsQuestionAndSeparateAnswerPage() async throws {
        let data = try await CompilationPDF.make(document)
        let pdf = try #require(PDFDocument(data: data))
        #expect(pdf.pageCount >= 2)
        let first = try #require(pdf.page(at: 0)?.string)
        let last = try #require(pdf.page(at: pdf.pageCount - 1)?.string)
        #expect(first.contains("椭圆"))
        #expect(!first.contains("答案与解析"))
        #expect(last.contains("答案与解析") && last.contains("AI 解析"))
        let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("CompilationPDF-conic-regression.pdf")
        try data.write(to: file)
    }

    @Test func invalidFormulaFailsInsteadOfExportingRawLatex() async throws {
        let invalid = CompilationPDF.Document(title: "错误公式", subtitle: "", includeAnswers: false,
            questions: [.init(label: "1", content: #"$\unknowncommand{x}$"#, answer: "", answerLabel: "", group: "")])
        await #expect(throws: (any Error).self) { try await CompilationPDF.make(invalid) }
    }
}
