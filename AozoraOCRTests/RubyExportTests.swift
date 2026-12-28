import Foundation
import Testing
@testable import AozoraOCR

struct RubyExportTests {
    private func render(_ text: String, format: ExportFormat) -> String {
        var page = OCRPage(sourceURL: URL(fileURLWithPath: "/tmp/synthetic.jpg"), order: 0)
        page.result = OCRResult(blocks: [TextBlock(type: .paragraph, text: text)])
        return TextExporter.render(project: BookProject(pages: [page]), format: format)
    }

    @Test func implicitAndExplicitRuby() {
        let source = "雨合羽《あまがっぱ》と｜星空《ほしぞら》と｜青い空《あおいそら》。"
        let markdown = render(source, format: .markdown)
        #expect(markdown == "<ruby>雨合羽<rt>あまがっぱ</rt></ruby>と<ruby>星空<rt>ほしぞら</rt></ruby>と<ruby>青い空<rt>あおいそら</rt></ruby>。\n")
        #expect(render(source, format: .aozora) == source + "\n")
    }

    @Test func nonHanBasesAreNotConverted() {
        let source = "かな《よみ》 カナ《よみ》 ABC《よみ》 123《よみ》 。《よみ》"
        #expect(render(source, format: .markdown) == source + "\n")
    }

    @Test func existingHTMLAndRubyAreNotRewritten() {
        let source = "<ruby>星空<rt>ほしぞら</rt></ruby> <span title=\"漢字《かんじ》\">本文</span> 漢字《かんじ》"
        let expected = "<ruby>星空<rt>ほしぞら</rt></ruby> <span title=\"漢字《かんじ》\">本文</span> <ruby>漢字<rt>かんじ</rt></ruby>\n"
        #expect(render(source, format: .markdown) == expected)
    }

    @Test func explicitMarkupIsNotConvertedTwice() {
        let source = "｜漢字《かんじ》と漢字《かんじ》"
        let expected = "<ruby>漢字<rt>かんじ</rt></ruby>と<ruby>漢字<rt>かんじ</rt></ruby>\n"
        #expect(render(source, format: .markdown) == expected)
    }
}
