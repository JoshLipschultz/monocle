import EmojiKit

/// The hand-picked plain-text symbols: `symbol|name|extra keywords`.
/// Names are what a Mac user would type; the builder adds each character's
/// Unicode name words as further keywords.
enum SymbolCatalog {
    static let groups: [(EmojiCategory, String)] = [
        (.keyboard, """
        ⌘|command key|cmd apple clover
        ⌥|option key|alt opt
        ⌃|control key|ctrl ctl caret
        ⇧|shift key|
        ⇪|caps lock key|capslock
        ⏎|return key|enter
        ⌤|enter key|numpad
        ⌫|delete key|backspace erase
        ⌦|forward delete key|del
        ⎋|escape key|esc
        ⇥|tab key|
        ⇤|backtab key|shift tab back
        ␣|space key|spacebar blank
        ⏏|eject key|
        ⇞|page up key|pgup
        ⇟|page down key|pgdn
        ⌧|clear key|
        ⏻|power symbol|on off standby
        \u{F8FF}|apple logo|mac
        """),
        (.arrows, """
        ←|left arrow|back west
        →|right arrow|forward east
        ↑|up arrow|north
        ↓|down arrow|south
        ↔|left right arrow|horizontal both
        ↕|up down arrow|vertical both
        ↖|up left arrow|home key northwest
        ↗|up right arrow|northeast
        ↘|down right arrow|end key southeast
        ↙|down left arrow|southwest
        ⇐|left double arrow|
        ⇒|right double arrow|implies
        ⇑|up double arrow|
        ⇓|down double arrow|
        ⇔|left right double arrow|iff equivalent
        ⟵|long left arrow|
        ⟶|long right arrow|
        ↦|maps to arrow|mapsto
        ↵|return arrow|enter carriage newline
        ↩|left hook arrow|return undo back
        ↪|right hook arrow|redo
        ↻|clockwise arrow|redo refresh reload rotate
        ↺|counterclockwise arrow|undo rotate anticlockwise
        ⇄|swap arrows|exchange left right
        ⇅|sort arrows|up down
        ➔|heavy right arrow|
        ➜|round right arrow|
        ▶|right triangle|play
        ◀|left triangle|
        ▲|up triangle|
        ▼|down triangle|
        ▸|small right triangle|disclosure collapsed
        ▾|small down triangle|disclosure expanded
        """),
        (.math, """
        ±|plus minus|
        ×|multiplication sign|times multiply
        ÷|division sign|divide
        −|minus sign|subtract
        ≠|not equal|inequality
        ≈|approximately equal|almost about
        ≤|less than or equal|
        ≥|greater than or equal|
        ≡|identical to|equivalent congruent
        ∞|infinity|
        √|square root|radical
        ∑|summation|sum sigma
        ∏|product sign|pi
        ∫|integral|
        ∂|partial derivative|
        ∆|delta|increment change
        ∇|nabla|del gradient
        π|pi|
        µ|micro|mu
        Ω|ohm|omega
        °|degree|temperature angle
        ′|prime|feet minutes
        ″|double prime|inches seconds
        ‰|per mille|permille thousand
        ∈|element of|in member
        ∉|not element of|
        ∩|intersection|
        ∪|union|
        ⊂|subset|
        ⊃|superset|
        ∅|empty set|null
        ∧|logical and|wedge
        ∨|logical or|vee
        ¬|not sign|negation
        ∀|for all|universal
        ∃|there exists|existential
        ∴|therefore|
        ∝|proportional to|
        ∘|ring operator|compose
        ⋅|dot operator|
        ∠|angle|
        ⊕|circled plus|xor
        ⊗|circled times|tensor
        ½|one half|fraction
        ⅓|one third|fraction
        ⅔|two thirds|fraction
        ¼|one quarter|fraction fourth
        ¾|three quarters|fraction fourths
        ¹|superscript one|
        ²|superscript two|squared
        ³|superscript three|cubed
        ℝ|real numbers|
        ℕ|natural numbers|
        ℤ|integers|
        ℚ|rational numbers|
        ℂ|complex numbers|
        α|alpha|greek
        β|beta|greek
        γ|gamma|greek
        δ|small delta|greek
        ε|epsilon|greek
        θ|theta|greek
        λ|lambda|greek
        σ|sigma|greek
        τ|tau|greek
        φ|phi|greek
        ω|small omega|greek
        """),
        (.currency, """
        $|dollar sign|usd
        €|euro sign|eur
        £|pound sign|sterling gbp
        ¥|yen sign|yuan jpy cny
        ¢|cent sign|
        ₹|rupee sign|indian inr
        ₽|ruble sign|rouble rub
        ₩|won sign|krw korean
        ₪|shekel sign|ils
        ₺|lira sign|turkish try
        ₫|dong sign|vnd
        ₴|hryvnia sign|uah
        ₦|naira sign|ngn
        ₱|peso sign|php
        ฿|baht sign|thb
        ₿|bitcoin sign|btc
        ₣|franc sign|
        ₸|tenge sign|kzt
        ₼|manat sign|azn
        ₾|lari sign|gel
        ¤|currency sign|generic
        ƒ|florin sign|guilder function
        """),
        (.punctuation, """
        —|em dash|long
        –|en dash|range
        …|ellipsis|dots
        •|bullet|dot
        ‣|triangular bullet|
        ◦|white bullet|hollow
        ·|middle dot|interpunct
        “|left double quote|curly opening
        ”|right double quote|curly closing
        ‘|left single quote|curly opening
        ’|right single quote|curly apostrophe
        „|low double quote|german
        «|left guillemet|angle quote
        »|right guillemet|angle quote
        ‹|left single guillemet|angle quote
        ›|right single guillemet|angle quote
        §|section sign|
        ¶|pilcrow|paragraph
        †|dagger|
        ‡|double dagger|
        ©|copyright|
        ®|registered trademark|
        ™|trademark|tm
        ℠|service mark|sm
        ¡|inverted exclamation mark|spanish
        ¿|inverted question mark|spanish
        ‽|interrobang|
        №|numero sign|number
        ℃|degree celsius|centigrade temperature
        ℉|degree fahrenheit|temperature
        ✓|check mark|tick done yes
        ✗|ballot x|cross no
        ★|black star|filled
        ☆|white star|outline
        ♪|eighth note|music
        ♭|flat sign|music
        ♯|sharp sign|music
        ■|black square|filled
        □|white square|outline
        ●|black circle|filled
        ○|white circle|outline
        ◆|black diamond|filled
        ◇|white diamond|outline
        """),
    ]

    struct Item { let string: String; var name: String; let keywords: [String]; let category: EmojiCategory }

    static var items: [Item] {
        var out: [Item] = []
        for (category, text) in groups {
            for line in text.split(separator: "\n") {
                let f = line.split(separator: "|", omittingEmptySubsequences: false)
                guard f.count == 3, !f[0].isEmpty, !f[1].isEmpty else { continue }
                out.append(Item(string: String(f[0]), name: String(f[1]),
                                keywords: f[2].split(separator: " ").map(String.init), category: category))
            }
        }
        return out
    }
}
