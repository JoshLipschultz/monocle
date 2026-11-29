// Prompt templates: the pure fill function and the built-ins.

import Foundation
import Testing
import HandoffKit

@Suite struct PromptTemplateFill {
    @Test func fillsTheText() {
        #expect(PromptTemplate.fill("Explain:\n\n{text}", text: "x") == "Explain:\n\nx")
    }

    @Test func withFilesTheTextAndItsBlankLinesGo() {
        #expect(PromptTemplate.fill("Summarise in 5 short bullets:\n\n{text}", text: nil) == "Summarise in 5 short bullets:")
        #expect(PromptTemplate.fill("Look at {text} closely", text: nil) == "Look at closely")
    }

    @Test func withoutATextPlaceholderTheTextGoesAfterThePrompt() {
        #expect(PromptTemplate.fill("Summarise this", text: "x") == "Summarise this\n\nx")
        #expect(PromptTemplate.fill("Summarise this", text: nil) == "Summarise this")
    }

    @Test func unknownPlaceholdersStayLiteral() {
        #expect(PromptTemplate.fill("Use {x} and {text}", text: "y") == "Use {x} and y")
        #expect(PromptTemplate.fill("func f() { {text} }", text: "a") == "func f() { a }")
    }

    @Test func placeholdersInTheHeldTextAreLeftAlone() {
        #expect(PromptTemplate.fill("In {lang} from {app}: {text}", text: "print(\"{lang} {app} {text}\")", app: "Xcode", language: "French")
                == "In French from Xcode: print(\"{lang} {app} {text}\")")
    }

    @Test func appAndLanguage() {
        #expect(PromptTemplate.fill("From {app}, into {lang}: {text}", text: "t", app: "Mail", language: "French")
                == "From Mail, into French: t")
        #expect(PromptTemplate.fill("{app}", text: nil) == "")
    }

    @Test func languageSettingOrTheMacsLanguage() {
        #expect(PromptTemplate.language(setting: " German ", locale: Locale(identifier: "fr_FR")) == "German")
        #expect(PromptTemplate.language(setting: "", locale: Locale(identifier: "fr_FR")) == "French")
        #expect(PromptTemplate.language(setting: "", locale: Locale(identifier: "en_GB")) == "English")
    }

    @Test func theSixDefaults() throws {
        #expect(PromptTemplate.defaults.map { $0.displayName(language: "English") }
                == ["Summarise", "Explain", "Explain This Error", "Fix Grammar", "Translate to English", "Review This Code"])
        #expect(PromptTemplate.defaults.allSatisfy { $0.template.contains("{text}") && $0.assistant == .claude })
        let data = try JSONEncoder().encode(PromptTemplate.defaults)
        #expect(try JSONDecoder().decode([PromptTemplate].self, from: data) == PromptTemplate.defaults)
    }
}
