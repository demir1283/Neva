import XCTest
@testable import Neva

final class LanguageTests: XCTestCase {
    func testTheFirstLanguageTheAppSpeaksWins() {
        XCTAssertEqual(AppLanguage.preferred(["pt-BR", "en"]), .pt)
        XCTAssertEqual(AppLanguage.preferred(["nl-NL", "de-AT", "en"]), .de)
        XCTAssertEqual(AppLanguage.preferred(["nl"]), .en)
        XCTAssertEqual(AppLanguage.preferred([]), .en)
        XCTAssertEqual(AppLanguage.of("tr_TR"), .tr)
        for language in AppLanguage.allCases { XCTAssertEqual(AppLanguage.of(language.tag), language) }
    }

    func testPhrasesKeepTheirValuesApart() {
        let name = "Anyma", n = 3
        let phrase: Phrase = "\(n) songs by \(name)"
        XCTAssertEqual(phrase.text, "3 songs by Anyma")
        XCTAssertEqual(phrase.template, "{0} songs by {1}")
        XCTAssertEqual(Translations.fill("{1}: {0} Titel", phrase.values), "Anyma: 3 Titel")
        // A value that looks like a place isn't filled again.
        XCTAssertEqual(Translations.fill("{0} · {1}", ["{1}", "x"]), "{1} · x")
        XCTAssertEqual(Translations.fill("{9} {a}", ["x"]), "{9} {a}")
    }

    func testNumberForms() {
        XCTAssertEqual([1, 2, 5, 11, 12, 21, 22, 25, 112].map(AppLanguage.ru.form), [0, 1, 2, 2, 2, 0, 1, 2, 2])
        XCTAssertEqual([0, 1, 2].map(AppLanguage.fr.form), [0, 0, 1])
        XCTAssertEqual([0, 1, 2].map(AppLanguage.de.form), [1, 0, 1])
        XCTAssertEqual([0, 1, 2].map(AppLanguage.ja.form), [0, 0, 0])
    }

    func testRowsAreKnownInEachLanguage() {
        XCTAssertTrue(YTWords.says("Yeniden dinleyin", .listenAgain, in: .tr))
        XCTAssertTrue(YTWords.says("Listen again", .listenAgain, in: .en))
        XCTAssertTrue(YTWords.says("Volver a escuchar", .listenAgain, in: .es))
        XCTAssertTrue(YTWords.says("INTERPRETEN", .artists, in: .de))
        XCTAssertTrue(YTWords.says("もう一度聴く", .listenAgain, in: .ja))
        XCTAssertTrue(YTWords.says("다시 듣기", .listenAgain, in: .ko))
        XCTAssertTrue(YTWords.is("Сегодня", .today, in: .ru))
        XCTAssertFalse(YTWords.is("Сегодня вечером", .today, in: .ru))
        // Another language's words don't count.
        XCTAssertFalse(YTWords.says("Super team", .forYou, in: .en))
    }
}
