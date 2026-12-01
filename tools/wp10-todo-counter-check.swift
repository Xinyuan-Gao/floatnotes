import Foundation

@main
struct WP10TodoCounterCheck {
    static func main() throws {
        let samples: [(String, String, TodoProgress?)] = [
            ("all unordered markers and both x cases", """
            - [x] one
            * [X] two
            + [x] three
            - [ ] four
            * [ ] five
            """, TodoProgress(completed: 3, total: 5)),
            ("all complete", "- [x] 一\n* [X] 二\n+ [x] 三\n- [x] 四\n- [X] 五",
             TodoProgress(completed: 5, total: 5)),
            ("empty checklist rows remain countable in the editor", "- [ ]\n- [x]  ",
             TodoProgress(completed: 1, total: 2)),
            ("nested spaces and tabs", """
            - parent
              - [X] first child
                * [ ] grandchild
            \t+ [x] sibling
            - [ ] root
            """, TodoProgress(completed: 2, total: 4)),
            ("quoted and ordered-list descendants", "> - [x] quoted\n\n1. parent\n   - [ ] child",
             TodoProgress(completed: 1, total: 2)),
            ("CRLF, bare CR, and tab separation", "-\t[ ] a\r\n* [x]\tb\r+ [X] c",
             TodoProgress(completed: 2, total: 3)),
            ("external UTF-8 BOM and Markdown line boundaries", "\u{FEFF}- [x] first\u{2028}- [x] same line\n- [ ] next",
             TodoProgress(completed: 1, total: 2)),
            ("backtick fence with longer closer and tilde fence", """
            ````markdown
            - [x] hidden
            ```
            - [ ] still hidden
            `````
            - [x] shown
            ~~~ text
            * [X] hidden
            ```
            + [ ] hidden
            ~~~
            - [ ] shown
            """, TodoProgress(completed: 1, total: 2)),
            ("nested fences including a same-line opener", """
            - ```markdown
              - [x] hidden
              ```
              - [ ] visible
            - parent
                ~~~~md
                * [x] hidden
                ~~~~
                * [X] visible
            """, TodoProgress(completed: 1, total: 2)),
            ("quoted fence does not hide outside notes", "> ~~~\n> - [x] hidden\n\n- [ ] visible",
             TodoProgress(completed: 0, total: 1)),
            ("fences and comments in quoted descendants of lists", """
            - > ```
              > - [x] hidden
              > ```
              - [ ] visible
            1. > <!--
               > - [x] hidden
               > -->
               - [x] visible
            """, TodoProgress(completed: 1, total: 2)),
            ("quoted-looking text cannot end an outer fence", "```\n> ```\n- [x] hidden\n```\n- [ ] visible",
             TodoProgress(completed: 0, total: 1)),
            ("multiple comments and normal content", """
            <!--
            - [X] hidden
            ```
            -->
            - [ ] visible <!-- same-line comment -->
            <!-- one --> <!--
            * [ ] hidden
            -->
            - [x] visible
            """, TodoProgress(completed: 1, total: 2)),
            ("nested and unterminated comments", """
            - parent
              <!--
              - [x] hidden
              -->
              - [x] visible
            <!--
            - [x] hidden to EOF
            """, TodoProgress(completed: 1, total: 1)),
            ("inline code, escapes and fences keep HTML openers literal", """
            `<!--`
            \\<!--
            ```html
            <!--
            ```
            - [X] visible
            """, TodoProgress(completed: 1, total: 1)),
            ("comment scanning handles long punctuation and a real opener",
             String(repeating: "\\", count: 8_000) + "<!--\n- [x] hidden\n-->\n- [ ] visible",
             TodoProgress(completed: 0, total: 1)),
            ("indent code and malformed markers", """
                - [x] indented code, not a list
            \t- [ ] tab-indented code

            Plain - [x] text
            \\- [x] escaped
            -[x] missing bullet separator
            - [x]glued
            - [ x ] extra brackets
            - [y] unknown state
            -     [x] indented code in a list
            - `[x]` literal
            """, nil),
            ("no tasks", "# Today\n\n- ordinary list\n\n`- [x] literal`\n", nil),
            ("empty file", "", nil)
        ]

        for (name, markdown, expected) in samples {
            let actual = MarkdownTodoCounter.count(in: markdown)
            guard actual == expected else {
                throw CheckFailure(message: "\(name): expected \(String(describing: expected)), got \(String(describing: actual))")
            }
            print("PASS \(name)")
        }
        print("PASS \(samples.count) Markdown task-counter cases")
    }

    private struct CheckFailure: Error, CustomStringConvertible {
        let message: String
        var description: String { message }
    }
}
