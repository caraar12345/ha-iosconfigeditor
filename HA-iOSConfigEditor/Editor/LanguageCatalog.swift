import Foundation
import Runestone
import TreeSitterAstroRunestone
import TreeSitterBashRunestone
import TreeSitterBicepRunestone
import TreeSitterCMakeRunestone
import TreeSitterCPPRunestone
import TreeSitterCRunestone
import TreeSitterCSSRunestone
import TreeSitterCSharpRunestone
import TreeSitterCommentRunestone
import TreeSitterDartRunestone
import TreeSitterDiffRunestone
import TreeSitterElixirRunestone
import TreeSitterElmRunestone
import TreeSitterFishRunestone
import TreeSitterGlimmerRunestone
import TreeSitterGoRunestone
import TreeSitterHCLRunestone
import TreeSitterHTMLRunestone
import TreeSitterHaskellRunestone
import TreeSitterJSDocRunestone
import TreeSitterJSON5Runestone
import TreeSitterJSONRunestone
import TreeSitterJavaRunestone
import TreeSitterJavaScriptRunestone
import TreeSitterJuliaRunestone
import TreeSitterLaTeXRunestone
import TreeSitterLuaRunestone
import TreeSitterMarkdownInlineRunestone
import TreeSitterMarkdownRunestone
import TreeSitterNixRunestone
import TreeSitterOCamlRunestone
import TreeSitterObjectiveCRunestone
import TreeSitterPHPRunestone
import TreeSitterPascalRunestone
import TreeSitterPerlRunestone
import TreeSitterProtoRunestone
import TreeSitterPythonRunestone
import TreeSitterRRunestone
import TreeSitterRegexRunestone
import TreeSitterRubyRunestone
import TreeSitterRustRunestone
import TreeSitterSCSSRunestone
import TreeSitterSQLRunestone
import TreeSitterScalaRunestone
import TreeSitterSvelteRunestone
import TreeSitterSwiftRunestone
import TreeSitterTOMLRunestone
import TreeSitterTSXRunestone
import TreeSitterTypeScriptRunestone
import TreeSitterXMLRunestone
import TreeSitterYAMLRunestone

/// Every Tree-sitter grammar from TreeSitterLanguages, plus file-name → language detection.
nonisolated enum LanguageCatalog {
    struct Entry: Sendable {
        let name: String
        let language: @Sendable () -> TreeSitterLanguage
        let extensions: Set<String>
        var fileNames: Set<String> = []
        /// Names other grammars use to inject this one (e.g. Markdown code fences, HTML `<script>`).
        var injectionNames: Set<String> = []
    }

    static let entries: [Entry] = [
        Entry(name: "YAML", language: { .yaml }, extensions: ["yaml", "yml"]),
        Entry(name: "JSON", language: { .json }, extensions: ["json", "jsonl", "webmanifest"]),
        Entry(name: "JSON5", language: { .json5 }, extensions: ["json5"]),
        Entry(name: "Python", language: { .python }, extensions: ["py", "pyi", "pyw"], injectionNames: ["py"]),
        Entry(name: "Bash", language: { .bash }, extensions: ["sh", "bash", "zsh", "env"],
              fileNames: [".bashrc", ".zshrc", ".profile", ".bash_profile"], injectionNames: ["sh", "shell", "zsh"]),
        Entry(name: "Fish", language: { .fish }, extensions: ["fish"]),
        Entry(name: "JavaScript", language: { .javaScript }, extensions: ["js", "mjs", "cjs", "jsx"],
              injectionNames: ["javascript", "js", "jsx"]),
        Entry(name: "TypeScript", language: { .typeScript }, extensions: ["ts", "mts", "cts"], injectionNames: ["typescript", "ts"]),
        Entry(name: "TSX", language: { .tsx }, extensions: ["tsx"]),
        Entry(name: "JSDoc", language: { .jsDoc }, extensions: [], injectionNames: ["jsdoc"]),
        Entry(name: "HTML", language: { .html }, extensions: ["html", "htm", "xhtml"]),
        Entry(name: "CSS", language: { .css }, extensions: ["css"]),
        Entry(name: "SCSS", language: { .scss }, extensions: ["scss"]),
        Entry(name: "Markdown", language: { .markdown }, extensions: ["md", "markdown", "mdx"], injectionNames: ["md"]),
        Entry(name: "Markdown (inline)", language: { .markdownInline }, extensions: [], injectionNames: ["markdown_inline"]),
        Entry(name: "TOML", language: { .toml }, extensions: ["toml"]),
        Entry(name: "XML", language: { .xml }, extensions: ["xml", "svg", "plist", "xsd", "xsl"]),
        Entry(name: "SQL", language: { .sql }, extensions: ["sql"]),
        Entry(name: "Lua", language: { .lua }, extensions: ["lua"]),
        Entry(name: "Go", language: { .go }, extensions: ["go"]),
        Entry(name: "Rust", language: { .rust }, extensions: ["rs"]),
        Entry(name: "Swift", language: { .swift }, extensions: ["swift"]),
        Entry(name: "C", language: { .c }, extensions: ["c", "h"]),
        Entry(name: "C++", language: { .cpp }, extensions: ["cpp", "cc", "cxx", "hpp", "hh", "hxx", "ino"], injectionNames: ["c++"]),
        Entry(name: "C#", language: { .cSharp }, extensions: ["cs"], injectionNames: ["c_sharp", "csharp"]),
        Entry(name: "Objective-C", language: { .objectiveC }, extensions: ["m", "mm"], injectionNames: ["objc"]),
        Entry(name: "Java", language: { .java }, extensions: ["java"]),
        Entry(name: "Scala", language: { .scala }, extensions: ["scala", "sc"]),
        Entry(name: "Dart", language: { .dart }, extensions: ["dart"]),
        Entry(name: "Ruby", language: { .ruby }, extensions: ["rb"], fileNames: ["Gemfile", "Rakefile"]),
        Entry(name: "PHP", language: { .php }, extensions: ["php"]),
        Entry(name: "Perl", language: { .perl }, extensions: ["pl", "pm"]),
        Entry(name: "R", language: { .r }, extensions: ["r"]),
        Entry(name: "Julia", language: { .julia }, extensions: ["jl"]),
        Entry(name: "Haskell", language: { .haskell }, extensions: ["hs"]),
        Entry(name: "OCaml", language: { .ocaml }, extensions: ["ml", "mli"]),
        Entry(name: "Elixir", language: { .elixir }, extensions: ["ex", "exs"]),
        Entry(name: "Elm", language: { .elm }, extensions: ["elm"]),
        Entry(name: "Pascal", language: { .pascal }, extensions: ["pas", "pp"]),
        Entry(name: "Nix", language: { .nix }, extensions: ["nix"]),
        Entry(name: "HCL", language: { .hcl }, extensions: ["hcl", "tf", "tfvars"], injectionNames: ["terraform"]),
        Entry(name: "Bicep", language: { .bicep }, extensions: ["bicep"]),
        Entry(name: "CMake", language: { .cmake }, extensions: ["cmake"], fileNames: ["CMakeLists.txt"]),
        Entry(name: "Protocol Buffers", language: { .proto }, extensions: ["proto"]),
        Entry(name: "LaTeX", language: { .latex }, extensions: ["tex", "sty", "cls"]),
        Entry(name: "Diff", language: { .diff }, extensions: ["diff", "patch"]),
        Entry(name: "Astro", language: { .astro }, extensions: ["astro"]),
        Entry(name: "Svelte", language: { .svelte }, extensions: ["svelte"]),
        Entry(name: "Glimmer", language: { .glimmer }, extensions: ["hbs", "handlebars"]),
        Entry(name: "Regex", language: { .regex }, extensions: [], injectionNames: ["regex"]),
        Entry(name: "Comment", language: { .comment }, extensions: [], injectionNames: ["comment"]),
    ]

    /// Picks a grammar from the file name, falling back to sniffing JSON (Home Assistant's `.storage/*` files have no
    /// extension but are JSON).
    static func entry(forFileName fileName: String, contents: String) -> Entry? {
        if let entry = entries.first(where: { $0.fileNames.contains(fileName) }) {
            return entry
        }
        let fileExtension = (fileName as NSString).pathExtension.lowercased()
        if !fileExtension.isEmpty, let entry = entries.first(where: { $0.extensions.contains(fileExtension) }) {
            return entry
        }
        if let first = contents.first(where: { !$0.isWhitespace }), first == "{" || first == "[" {
            return entries.first { $0.name == "JSON" }
        }
        return nil
    }

    /// Resolves names used by injection queries (e.g. a Markdown ```` ```yaml ```` fence).
    static func language(named name: String) -> TreeSitterLanguage? {
        let name = name.lowercased()
        let entry = entries.first {
            $0.name.lowercased() == name || $0.injectionNames.contains(name) || $0.extensions.contains(name)
        }
        return entry?.language()
    }
}

/// Supplies embedded languages to Runestone on demand.
nonisolated final class CatalogLanguageProvider: TreeSitterLanguageProvider {
    func treeSitterLanguage(named languageName: String) -> TreeSitterLanguage? {
        LanguageCatalog.language(named: languageName)
    }
}
