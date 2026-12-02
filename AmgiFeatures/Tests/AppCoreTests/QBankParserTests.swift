//
//  QBankParserTests.swift
//  AppCoreTests
//

import Foundation
import Testing
@testable import AppCore

@Suite struct QBankParserTests {
    private func line(_ text: String, _ top: Double, green: Bool = false, red: Bool = false) -> ScanBlock {
        .line(ScanLine(text: text, isGreen: green, hasRedMark: red, top: top, height: 30))
    }

    /// Question 1 from a Marrow review screen, split over two screenshots
    /// that overlap by two lines.
    private var pages: [[ScanBlock]] {
        let first: [ScanBlock] = [
            line("9:26 AM", 0),
            line("Review", 60),
            line("1 - 5 6 - 10 11 - 15", 120),
            line("1. Identify the diagnosis from the X-ray", 200),
            line("given below.", 235),
            .image(file: "xray.jpg", touchesTop: false, touchesBottom: false),
            line("Image Attribution and License", 900),
            line("A. Perthes disease [31%]", 960, red: true),
            line("B. DDH [11%]", 1000),
            line("C. SCFE [14%]", 1040),
            line("D. Achondroplasia [44%]", 1080, green: true),
            line("44% of the people got this right", 1150),
            line("© Marrow QBank v3.0 - Dec2018 - MCQID MB6588", 1200),
            line("someone@gmail.com", 1235),
            line("Achondroplasia is a congenital genetic disorder", 1290),
            line("resulting in rhizomelic dwarfism.", 1322),
        ]
        let second: [ScanBlock] = [
            line("Achondroplasia is a congenital genetic disorder", 100),
            line("resulting in rhizomelic dwarfism.", 132),
            line("The champagne glass pelvis is a sign", 200),
            line("in achondroplasia.", 232),
            .image(file: "glass.jpg", touchesTop: false, touchesBottom: false),
            line("#ImageBased #recentNEET", 900),
            line("Report error Share MCQ", 950),
            line("MCQ ID: MB6588", 1000),
            line("Reference", 1050),
            line("Sutton's Radiology and Imaging Page nos 1138-1140", 1085),
            line("2. Identify the incorrectly matched pair about", 1200),
            line("achondroplasia.", 1232),
            line("A. Pelvis: champagne glass shape [6%]", 1300),
        ]
        return [first, second]
    }

    @Test func parsesImageQuestionAcrossOverlappingScreenshots() throws {
        let blocks = QBankParser.stitch(pages)
        let questions = QBankParser.parse(blocks)
        let q = try #require(questions.first)
        #expect(q.number == 1)
        #expect(q.stem == "Identify the diagnosis from the X-ray given below.")
        #expect(q.questionImages == ["xray.jpg"])
        #expect(q.options == ["Perthes disease", "DDH", "SCFE", "Achondroplasia"])
        #expect(q.correctAnswer == "Achondroplasia")
        #expect(q.chosenIndex == 0)
        #expect(q.percentRight == 44)
        #expect(q.mcqID == "MB6588")
        #expect(q.hashtags == ["ImageBased", "recentNEET"])
        #expect(q.reference?.hasPrefix("Sutton's Radiology") == true)
        #expect(q.isImageQuestion)
        #expect(q.suggestedStyle == .recall)
        #expect(q.uncertainJoin == false)
        // The overlapping lines appear once.
        let text = q.explanationText
        #expect(text.components(separatedBy: "congenital genetic disorder").count == 2)
        #expect(q.allImages.contains("glass.jpg"))
        // The second question starts and is an "incorrectly matched" one.
        #expect(questions.count == 2)
        #expect(questions[1].needsOptions)
    }

    @Test func cardsPutAnswerOnTheBackOnly() throws {
        let q = try #require(QBankParser.parse(QBankParser.stitch(pages)).first)
        let cards = QBankCardBuilder.cards(for: q, options: QBankCardOptions(style: .recall, reverseImageCard: true))
        #expect(cards.count == 2)
        #expect(!cards[0].front.contains("Achondroplasia"))
        #expect(cards[0].front.contains("xray.jpg"))
        #expect(cards[0].back.contains("Achondroplasia"))
        #expect(!cards[0].front.contains("glass.jpg"))
        let tags = QBankCardBuilder.tags(for: q, chapterTag: "Marrow_ED8::Radiology::Skeletal::01_Dysplasias")
        #expect(tags.contains("QBank_extra"))
        #expect(tags.contains("QBank_extra::id::MB6588"))
    }

    @Test func noiseLinesAreDropped() {
        #expect(QBankParser.isNoise("someone@gmail.com"))
        #expect(QBankParser.isNoise("Report error Share MCQ"))
        #expect(QBankParser.isNoise("Image Attribution and License"))
        #expect(!QBankParser.isNoise("Achondroplasia is a congenital disorder"))
    }
}
