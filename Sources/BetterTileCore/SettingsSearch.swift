// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import Foundation

/// One thing the Settings search can find: a page, a group or a setting.
public struct SearchEntry: Equatable, Sendable {
    public var title: String
    /// Plain words and short phrases a person might type instead of the title.
    public var keywords: [String]
    /// Keywords that name this exact thing elsewhere. The whole name finds this entry before one with that title.
    public var names: [String]
    public var group: String?
    public var page: String
    /// Added to the score of a match. A setting inside a sheet or a long list has a negative value, so a
    /// setting on the page itself wins a tie.
    public var priority: Double

    public init(title: String, keywords: [String] = [], names: [String] = [], group: String? = nil, page: String, priority: Double = 0) {
        self.title = title
        self.keywords = keywords
        self.names = names
        self.group = group
        self.page = page
        self.priority = priority
    }
}

/// One found entry.
public struct SearchHit: Equatable, Sendable {
    /// The entry's position in the list the index was made from.
    public var entry: Int
    public var score: Double
    /// The parts of the entry's title that matched, in order. Empty when only a synonym, the group or the page matched.
    public var titleRanges: [Range<String.Index>]
}

public struct SearchResults: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// The phrase has no letters or digits, or only small words that start nothing.
        case blank
        case matches
        /// Nothing matches. `hits` holds the few entries that look most like the phrase; it can be empty.
        case closest
    }

    public var kind: Kind
    /// Best first.
    public var hits: [SearchHit]

    public static let blank = SearchResults(kind: .blank, hits: [])
}

/// Finds entries by what a person types. Matching ignores case, accents and small words, accepts the start
/// of a word, another form of it, a synonym, British spelling, and one typing error in a word of five
/// letters or more.
///
/// An entry must match every word that any entry matches. When no entry does, the entries that match the
/// most telling words are returned. A page name alone finds the page, not everything on it.
public struct SearchIndex: Sendable {
    private struct Field: Sendable {
        /// Word numbers in reading order, without small words unless nothing else is left.
        var words: [Int]
        /// `pairs[i]` is words `i` and `i + 1` written as one, such as "doubleclick".
        var pairs: [Int]
    }

    private struct Entry: Sendable {
        var title: Field
        /// The character range of each title word.
        var titleRanges: [Range<String.Index>]
        var titleTokens: [String]
        var keywords: [Field]
        var names: [Field]
        var group: Field
        var page: Field
        var priority: Double
        /// The text of the title, to turn a match length into a range.
        var text: String
    }

    private struct Concept: Sendable {
        var phrases: [[Int]]
    }

    /// Something the person typed: one word, or two typed apart that the index writes as one.
    private struct Term {
        var covers: Range<Int>
        /// How well this term matches each known word, 0 to 1.
        var quality: [Double]
        /// The letters of a title word to mark; nil marks the whole word.
        var length: Int?
    }

    /// Another way to say one or more typed words.
    private struct Alternate {
        var covers: Range<Int>
        var words: [Int]
        var quality: Double
    }

    private var words: [String] = []
    private var stems: [Int] = []
    private var numbers: [String: Int] = [:]
    private var stemNumbers: [String: Int] = [:]
    /// Words an entry holds. The rest come only from the synonym list.
    private var isIndexed: [Bool] = []
    private var isPair: [Bool] = []
    private var entries: [Entry] = []
    private var concepts: [Concept] = []

    private enum Weight {
        static let title = 100.0
        static let keyword = 72.0
        static let group = 40.0
        static let page = 28.0
        static let synonym = 0.7
        static let correction = 0.75
    }

    public init(_ source: [SearchEntry], concepts synonyms: [[String]] = SearchConcepts.all) {
        entries = source.map { entry in
            let tokens = SearchText.tokens(entry.title)
            let kept = tokens.filter { !SearchText.isSmall($0.text) }
            let used = kept.isEmpty ? tokens : kept
            return Entry(
                title: field(used.map(\.text)), titleRanges: used.map(\.range), titleTokens: tokens.map(\.text),
                keywords: (entry.keywords + entry.names).map { field(SearchText.words($0)) },
                names: entry.names.map { field(SearchText.words($0)) },
                group: field(SearchText.words(entry.group ?? "")), page: field(SearchText.words(entry.page)),
                priority: entry.priority, text: entry.title)
        }
        concepts = synonyms.map { group in
            Concept(phrases: group.map { phrase in SearchText.words(phrase).map { number($0, indexed: false) } })
        }
    }

    private mutating func field(_ text: [String]) -> Field {
        Field(words: text.map { number($0, indexed: true) },
              pairs: zip(text, text.dropFirst()).map { number($0 + $1, indexed: true, pair: true) })
    }

    private mutating func number(_ word: String, indexed: Bool, pair: Bool = false) -> Int {
        if let known = numbers[word] {
            if indexed { isIndexed[known] = true }
            if !pair { isPair[known] = false }
            return known
        }
        let stem = SearchText.stem(word)
        let stemNumber = stemNumbers[stem] ?? stemNumbers.count
        stemNumbers[stem] = stemNumber
        numbers[word] = words.count
        words.append(word)
        stems.append(stemNumber)
        isIndexed.append(indexed)
        isPair.append(pair)
        return words.count - 1
    }

    // MARK: - Search

    /// The entries that match `phrase`, best first.
    public func results(for phrase: String) -> SearchResults {
        let typed = SearchText.tokens(phrase).map(\.text)
        guard !typed.isEmpty else { return .blank }
        let kept = typed.filter { !SearchText.isSmall($0) }
        // Small words alone are the start of a phrase, not a failed search. One can still start a longer word,
        // and an entry can have a keyword of small words only, such as "turn off".
        if kept.isEmpty, typed.count > 1 {
            let hits = entries.indices.compactMap { index -> SearchHit? in
                let isNamed = entries[index].keywords.contains { $0.words.count == typed.count
                    && SearchText.starts($0.words.map { words[$0] }, with: typed) }
                return isNamed ? SearchHit(entry: index, score: Weight.keyword + entries[index].priority, titleRanges: []) : nil
            }
            guard !hits.isEmpty else { return .blank }
            return SearchResults(kind: .matches, hits: hits.sorted { $0.score == $1.score ? $0.entry < $1.entry : $0.score > $1.score })
        }
        // Each word is compared with the whole vocabulary, so a page of pasted text must not count in full.
        let query = Array((kept.isEmpty ? typed : kept).prefix(12))
        let terms = terms(for: query)
        let alternates = alternates(for: terms)
        var found = entries.map { score($0, count: query.count, terms: terms, alternates: alternates) }

        // A word nothing matches says nothing about the entries that match the others.
        let reach = query.indices.map { word in found.count(where: { $0.words[word] > 0 }) }
        let telling = reach.indices.filter { reach[$0] > 0 }
        guard !telling.isEmpty else { return kept.isEmpty ? .blank : closest(to: query) }
        let whole = found.indices.filter { index in
            found[index].isOwn && telling.allSatisfy { found[index].words[$0] > 0 }
        }
        var hits: [SearchHit]
        if whole.isEmpty {
            // Rare words say more than words such as "window".
            let weights = reach.map { $0 == 0 ? 0 : 1 / log(2 + Double($0)) }
            let total = weights.reduce(0, +)
            hits = found.indices.compactMap { index in
                guard found[index].isOwn else { return nil }
                let share = telling.reduce(0) { $0 + (found[index].words[$1] > 0 ? weights[$1] : 0) } / total
                return share >= 0.4 ? hit(index, found[index], words: telling, scale: share * share) : nil
            }
        } else {
            for index in whole { found[index].bonus += phraseBonus(entries[index], typed: typed, query: query) }
            hits = whole.map { hit($0, found[$0], words: telling, scale: 1) }
        }
        // Two unknown words beside one common match are not an answer.
        if hits.isEmpty || Double(telling.count) < Double(query.count) * 0.5 { return closest(to: query, hits: hits) }
        hits.sort { $0.score == $1.score ? $0.entry < $1.entry : $0.score > $1.score }
        // A whole title gets a large bonus, which must not hide the other results.
        let cut = min(hits[0].score, Weight.title + 10) * 0.6
        return SearchResults(kind: .matches, hits: hits.filter { $0.score >= cut })
    }

    private struct Score {
        /// The best score of each typed word.
        var words: [Double]
        /// True when a word matched the title, a synonym or the group, not only the page.
        var isOwn = false
        var bonus = 0.0
        var ranges: [Range<String.Index>] = []
    }

    private func score(_ entry: Entry, count: Int, terms: [Term], alternates: [Alternate]) -> Score {
        var score = Score(words: Array(repeating: 0, count: count))
        var marked: [Int: Int?] = [:]
        func add(_ value: Double, _ covers: Range<Int>, own: Bool = true) {
            guard value > 0 else { return }
            if own { score.isOwn = true }
            for word in covers { score.words[word] = max(score.words[word], value) }
        }
        for term in terms {
            var best = (quality: 0.0, place: -1, width: 1)
            for (place, word) in entry.title.words.enumerated() where term.quality[word] > best.quality {
                best = (term.quality[word], place, 1)
            }
            for (place, word) in entry.title.pairs.enumerated() where term.quality[word] > best.quality {
                best = (term.quality[word], place, 2)
            }
            if best.quality > 0 {
                add(Weight.title * best.quality + (best.place == 0 ? 3 : 0), term.covers)
                if best.width == 2 { marked[best.place + 1] = .some(nil) }
                // A longer mark wins when two typed words match one title word.
                if let old = marked[best.place], old == nil || (old ?? 0) >= (term.length ?? .max) {} else {
                    marked[best.place] = .some(best.width == 2 ? nil : term.length)
                }
            }
            let keyword = entry.keywords.reduce(0) { max($0, quality(of: term, in: $1)) }
            add(Weight.keyword * keyword, term.covers)
            add(Weight.group * quality(of: term, in: entry.group), term.covers)
            add(Weight.page * quality(of: term, in: entry.page), term.covers, own: false)
        }
        for alternate in alternates {
            let quality = alternate.quality * Weight.synonym
            if let places = places(of: alternate.words, in: entry.title.words) {
                add(Weight.title * quality, alternate.covers)
                for place in places where marked[place] == nil { marked[place] = .some(nil) }
            }
            if entry.keywords.contains(where: { places(of: alternate.words, in: $0.words) != nil }) {
                add(Weight.keyword * quality, alternate.covers)
            }
            if places(of: alternate.words, in: entry.group.words) != nil { add(Weight.group * quality, alternate.covers) }
            if places(of: alternate.words, in: entry.page.words) != nil {
                add(Weight.page * quality, alternate.covers, own: false)
            }
        }
        if !marked.isEmpty {
            score.bonus += 12 * Double(marked.count) / Double(entry.title.words.count)
            score.ranges = marked.keys.sorted().map { place in
                let range = entry.titleRanges[place]
                guard let length = marked[place] ?? nil,
                      let end = entry.text.index(range.lowerBound, offsetBy: length, limitedBy: range.upperBound)
                else { return range }
                return range.lowerBound..<end
            }
        }
        return score
    }

    private func quality(of term: Term, in field: Field) -> Double {
        let single = field.words.reduce(0) { max($0, term.quality[$1]) }
        return field.pairs.reduce(single) { max($0, term.quality[$1]) }
    }

    /// The places of all `alternate` words, or nil when one is missing. Another form of a word counts.
    private func places(of alternate: [Int], in field: [Int]) -> [Int]? {
        var places: [Int] = []
        for word in alternate {
            guard let place = field.firstIndex(where: { stems[$0] == stems[word] }) else { return nil }
            places.append(place)
        }
        return places
    }

    private func hit(_ index: Int, _ found: Score, words: [Int], scale: Double) -> SearchHit {
        let mean = words.reduce(0) { $0 + found.words[$1] } / Double(words.count)
        return SearchHit(entry: index, score: (mean + found.bonus) * scale + entries[index].priority,
                         titleRanges: found.ranges)
    }

    /// Extra score for text that reads like the phrase: the whole title, the start of the title, then the
    /// same for one synonym.
    private func phraseBonus(_ entry: Entry, typed: [String], query: [String]) -> Double {
        var bonus = 0.0
        if SearchText.starts(entry.titleTokens, with: typed) || SearchText.starts(entry.title.words.map { words[$0] }, with: query) {
            bonus = entry.titleTokens.count == typed.count || entry.title.words.count == query.count ? 60 : 30
        }
        for keyword in entry.keywords where bonus < 34 && SearchText.starts(keyword.words.map { words[$0] }, with: query) {
            bonus = max(bonus, keyword.words.count == query.count ? 34 : 10)
        }
        // More than a whole title gets, because a title word also scores higher than a keyword.
        if entry.names.contains(where: { isName($0, query) }) { bonus = 110 }
        return bonus
    }

    /// The same words, where the last can still be unfinished. Another form of a word is another name.
    private func isName(_ name: Field, _ query: [String]) -> Bool {
        let name = name.words.map { words[$0] }
        return name.count == query.count && name.dropLast() == query.dropLast() && name.last!.hasPrefix(query.last!)
    }

    // MARK: - Typed words

    private func terms(for query: [String]) -> [Term] {
        var terms = query.enumerated().map { place, word in
            term(word, covers: place..<(place + 1)) ?? correction(word, covers: place..<(place + 1))
        }
        for place in query.indices.dropLast() {
            let joined = query[place] + query[place + 1]
            if joined.count > 4, let term = term(joined, covers: place..<(place + 2), whole: true) { terms.append(term) }
        }
        return terms
    }

    /// - Parameter whole: Accepts only a whole word, for two words typed apart.
    private func term(_ word: String, covers: Range<Int>, whole: Bool = false) -> Term? {
        let stem = stemNumbers[SearchText.stem(word)]
        var isKnown = false
        let count = word.count
        let quality = words.indices.map { index -> Double in
            var quality = 0.0
            let other = words[index]
            if other == word {
                quality = 1
            } else if stems[index] == stem {
                quality = 0.95
            } else if !whole, other.hasPrefix(word), !isPair[index] || count > 4 {
                quality = 0.78 + 0.14 * Double(count) / Double(other.count)
            }
            if quality > 0 { isKnown = true }
            return quality
        }
        return isKnown ? Term(covers: covers, quality: quality, length: count) : nil
    }

    /// The known words one typing error away from `word`. A whole word wins over the start of a longer one.
    private func correction(_ word: String, covers: Range<Int>) -> Term {
        let letters = Array(word)
        guard letters.count >= 5 else { return Term(covers: covers, quality: words.map { _ in 0 }, length: nil) }
        var quality = words.map { other in
            other.count >= 4 && SearchText.isOneTypo(letters, Array(other)) ? Weight.correction : 0
        }
        if !quality.contains(where: { $0 > 0 }) {
            quality = words.map { other in
                let other = Array(other)
                guard other.count > letters.count, other[0] == letters[0] else { return 0 }
                let starts = (letters.count - 1)...min(letters.count + 1, other.count)
                return starts.contains { SearchText.isOneTypo(letters, Array(other[..<$0])) } ? Weight.correction * 0.85 : 0
            }
        }
        return Term(covers: covers, quality: quality, length: nil)
    }

    private func alternates(for terms: [Term]) -> [Alternate] {
        let singles = terms.filter { $0.covers.count == 1 }
        // "Hide" typed as "hid" is still "hide", but "sh" is not yet "shade".
        func quality(_ term: Term, _ word: Int) -> Double {
            let quality = term.quality[word]
            return quality < 0.95 && (term.length ?? 5) < 4 ? 0 : quality
        }
        var alternates: [Alternate] = []
        for concept in concepts {
            for (place, phrase) in concept.phrases.enumerated() where phrase.count <= singles.count {
                for start in 0...(singles.count - phrase.count) {
                    let best = phrase.indices.reduce(1.0) { min($0, quality(singles[start + $1], phrase[$1])) }
                    guard best > 0 else { continue }
                    for (other, words) in concept.phrases.enumerated() where other != place {
                        alternates.append(Alternate(covers: start..<(start + phrase.count), words: words, quality: best))
                    }
                }
            }
        }
        return alternates
    }

    // MARK: - No match

    /// A few entries whose title or synonyms look most like the typed words.
    private func closest(to query: [String], hits: [SearchHit] = []) -> SearchResults {
        if !hits.isEmpty {
            let sorted = hits.sorted { $0.score == $1.score ? $0.entry < $1.entry : $0.score > $1.score }
            return SearchResults(kind: .closest, hits: Array(sorted.prefix(4)))
        }
        let typed = query.map(Array.init).filter { $0.count >= 4 }
        guard !typed.isEmpty else { return SearchResults(kind: .closest, hits: []) }
        let likeness = words.indices.map { index -> Double in
            guard isIndexed[index], !isPair[index], words[index].count >= 4 else { return 0 }
            let other = Array(words[index])
            return typed.reduce(0) { max($0, SearchText.likeness($1, other)) }
        }
        let scored = entries.indices.compactMap { index -> SearchHit? in
            let title = entries[index].title.words.reduce(0) { max($0, likeness[$1]) }
            let keyword = entries[index].keywords.flatMap(\.words).reduce(0) { max($0, likeness[$1]) }
            let best = max(title, keyword * 0.9)
            guard best >= 0.5 else { return nil }
            return SearchHit(entry: index, score: best * 100 + entries[index].priority, titleRanges: [])
        }
        return SearchResults(kind: .closest, hits: Array(scored.sorted {
            $0.score == $1.score ? $0.entry < $1.entry : $0.score > $1.score
        }.prefix(4)))
    }
}

/// The text rules of the search.
enum SearchText {
    struct Token: Equatable {
        var text: String
        var range: Range<String.Index>
    }

    /// The words of `text`, folded: lower case, no accents, American spelling. A modifier symbol reads as its name.
    static func tokens(_ text: String) -> [Token] {
        var tokens: [Token] = []
        var start: String.Index?
        func close(at end: String.Index) {
            guard let from = start else { return }
            start = nil
            let word = fold(String(text[from..<end]))
            if !word.isEmpty { tokens.append(Token(text: word, range: from..<end)) }
        }
        for index in text.indices {
            let character = text[index]
            if character.isLetter || character.isNumber {
                if start == nil { start = index }
            } else if character == "'" || character == "’" {
                continue
            } else {
                close(at: index)
                if let name = symbols[character] {
                    tokens.append(Token(text: name, range: index..<text.index(after: index)))
                }
            }
        }
        close(at: text.endIndex)
        return tokens
    }

    private static let symbols: [Character: String] = [
        "⌘": "command", "⌥": "option", "⇧": "shift", "⌃": "control", "⇥": "tab", "⎋": "escape",
    ]

    /// The folded words of `text` without small words, or all of them when nothing else is left.
    static func words(_ text: String) -> [String] {
        let all = tokens(text).map(\.text)
        let kept = all.filter { !isSmall($0) }
        return kept.isEmpty ? all : kept
    }

    private static func fold(_ word: String) -> String {
        let plain = word.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .filter { $0 != "'" && $0 != "’" }
        return american(plain)
    }

    /// Words that carry no meaning on their own in a settings search.
    static func isSmall(_ word: String) -> Bool { small.contains(word) }

    private static let small: Set<String> = [
        "a", "an", "the", "of", "to", "in", "on", "at", "for", "with", "and", "or", "is", "are", "be", "it", "its",
        "this", "that", "my", "me", "i", "do", "does", "dont", "how", "can", "where", "what", "whats", "when", "why", "which", "from",
        "by", "as", "into", "if", "so", "want", "please", "set", "setting", "settings", "preference", "preferences",
        "change", "adjust", "configure", "customize", "make", "turn", "go", "enable", "disable", "off", "use", "get",
        "bettertile", "between", "while", "than", "not", "no", "stop", "too",
    ]

    /// American spelling. Both the index and the typed words pass through here, so a word this changes
    /// wrongly still matches itself.
    private static func american(_ word: String) -> String {
        for (british, american) in spellings where word.hasPrefix(british) {
            return american + word.dropFirst(british.count)
        }
        guard word.count >= 7 else { return word }
        for (british, american) in [("ise", "ize"), ("ised", "ized"), ("ises", "izes"), ("ising", "izing"),
                                    ("isation", "ization"), ("iser", "izer")] where word.hasSuffix(british) {
            return word.dropLast(british.count) + american
        }
        return word
    }

    private static let spellings: [(String, String)] = [
        ("colour", "color"), ("centre", "center"), ("centring", "centering"), ("grey", "gray"), ("behaviour", "behavior"),
        ("favourite", "favorite"), ("neighbour", "neighbor"), ("licence", "license"), ("catalogue", "catalog"),
        ("labell", "label"), ("cancell", "cancel"), ("dialogue", "dialog"), ("programme", "program"),
    ]

    /// A shared root for the forms of a word: "gaps" and "gap", "dimming" and "dim", "transparent" and
    /// "transparency". It is only compared with other roots, so it need not be a word.
    static func stem(_ word: String) -> String {
        // "Spacing" is a gap, and "space" is a desktop.
        if word == "spacing" { return word }
        var root = word
        func drop(_ suffix: String, over length: Int, adding replacement: String = "") -> Bool {
            guard root.count > length, root.hasSuffix(suffix) else { return false }
            root = root.dropLast(suffix.count) + replacement
            return true
        }
        if !drop("ies", over: 4, adding: "y"), !root.hasSuffix("ss"), !root.hasSuffix("us"), !root.hasSuffix("is") {
            _ = drop("s", over: 3)
        }
        if drop("ing", over: 5) || drop("ed", over: 4) || drop("er", over: 5) {
            if let last = root.last, root.count > 3, root.dropLast().last == last, !"ls".contains(last) { root.removeLast() }
        } else if !drop("ency", over: 6, adding: "ent"), !drop("ancy", over: 6, adding: "ant") {
            _ = drop("ion", over: 7)
        }
        _ = drop("e", over: 4)
        return root
    }

    /// True when the words of `text` start with `phrase`. The last word of `phrase` may be unfinished.
    static func starts(_ text: [String], with phrase: [String]) -> Bool {
        guard text.count >= phrase.count, let last = phrase.last else { return false }
        for (word, typed) in zip(text, phrase.dropLast()) where word != typed && stem(word) != stem(typed) { return false }
        let word = text[phrase.count - 1]
        return word.hasPrefix(last) || stem(word) == stem(last)
    }

    /// True for one inserted, missing, wrong or swapped letter.
    static func isOneTypo(_ first: [Character], _ second: [Character]) -> Bool {
        let (long, short) = first.count >= second.count ? (first, second) : (second, first)
        guard long.count - short.count <= 1 else { return false }
        var start = 0
        while start < short.count, long[start] == short[start] { start += 1 }
        if long.count > short.count { return long[(start + 1)...] == short[start...] }
        guard start < short.count else { return false }
        if long[(start + 1)...] == short[(start + 1)...] { return true }
        return start + 1 < short.count && long[start] == short[start + 1] && long[start + 1] == short[start]
            && long[(start + 2)...] == short[(start + 2)...]
    }

    /// How much two words look alike, 0 to 1: shared letter pairs, or one inside the other.
    static func likeness(_ first: [Character], _ second: [Character]) -> Double {
        let (long, short) = first.count >= second.count ? (first, second) : (second, first)
        if String(long).contains(String(short)) { return 0.6 + 0.4 * Double(short.count) / Double(long.count) }
        func pairs(_ word: [Character]) -> [String] { zip(word, word.dropFirst()).map { String([$0, $1]) } }
        var rest = pairs(long)
        let all = rest.count + short.count - 1
        var shared = 0
        for pair in pairs(short) {
            guard let place = rest.firstIndex(of: pair) else { continue }
            rest.remove(at: place)
            shared += 1
        }
        return 2 * Double(shared) / Double(all)
    }
}
