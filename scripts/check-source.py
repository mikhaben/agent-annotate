import os
import sys

LINE_LIMIT = 1000
LANGUAGES = {".swift": "swift", ".rs": "rust", ".h": "c", ".modulemap": "c"}
SKIPPED_DIRECTORIES = {".build", ".git", ".swiftpm", "build", "target"}
ALLOWED_DIRECTIVES = {("Package.swift", 1): "// swift-tools-version:"}


class Scanner:
    def __init__(self, text, language):
        self.text = text
        self.language = language
        self.index = 0
        self.comments = []

    def peek(self, offset=0):
        position = self.index + offset
        return self.text[position] if position < len(self.text) else ""

    def starts(self, token):
        return self.text.startswith(token, self.index)

    def line(self):
        return self.text.count("\n", 0, self.index) + 1

    def scan(self, closing=None):
        depth = 0
        while self.index < len(self.text):
            character = self.peek()
            if closing and character == "(":
                depth += 1
            elif closing and character == ")":
                if depth == 0:
                    self.index += 1
                    return
                depth -= 1
            if self.starts("//"):
                self.line_comment()
            elif self.starts("/*"):
                self.block_comment()
            elif not self.string_or_char():
                self.index += 1

    def line_comment(self):
        start = self.index
        end = self.text.find("\n", start)
        end = len(self.text) if end < 0 else end
        self.comments.append((self.line(), self.text[start:end]))
        self.index = end

    def block_comment(self):
        line = self.line()
        start = self.index
        nests = self.language != "c"
        depth = 0
        while self.index < len(self.text):
            if self.starts("/*") and (nests or depth == 0):
                depth += 1
                self.index += 2
            elif self.starts("*/"):
                depth -= 1
                self.index += 2
                if depth == 0:
                    break
            else:
                self.index += 1
        self.comments.append((line, self.text[start:self.index].splitlines()[0]))

    def string_or_char(self):
        if self.language == "swift":
            return self.swift_string()
        if self.language == "rust":
            return self.rust_literal()
        return self.c_literal()

    def swift_string(self):
        hashes = 0
        while self.peek(hashes) == "#":
            hashes += 1
        if self.peek(hashes) != '"':
            return False
        self.index += hashes
        quotes = '"""' if self.starts('"""') else '"'
        self.index += len(quotes)
        terminator = quotes + "#" * hashes
        escape = "\\" + "#" * hashes
        while self.index < len(self.text):
            if self.starts(terminator):
                self.index += len(terminator)
                return True
            if self.starts(escape):
                self.index += len(escape)
                if self.peek() == "(":
                    self.index += 1
                    self.scan(closing=")")
                else:
                    self.index += 1
            else:
                self.index += 1
        return True

    def rust_literal(self):
        previous = self.text[self.index - 1] if self.index else ""
        if previous.isalnum() or previous == "_":
            return self.peek() == '"' and self.quoted('"')
        prefix = 0
        while prefix < 2 and self.peek(prefix) in ("b", "c", "r") and self.peek(prefix):
            prefix += 1
        raw = "r" in self.text[self.index:self.index + prefix]
        hashes = 0
        if raw:
            while self.peek(prefix + hashes) == "#":
                hashes += 1
        opening = self.peek(prefix + hashes)
        if opening == '"' and (raw or hashes == 0):
            self.index += prefix + hashes + 1
            if raw:
                end = self.text.find('"' + "#" * hashes, self.index)
                self.index = len(self.text) if end < 0 else end + 1 + hashes
                return True
            return self.quoted('"', opened=True)
        if opening == "'" and not raw and hashes == 0:
            self.index += prefix
            return self.rust_char()
        return False

    def rust_char(self):
        if self.peek(1) == "\\" or self.peek(2) == "'":
            return self.quoted("'")
        self.index += 1
        return True

    def c_literal(self):
        if self.peek() in ('"', "'"):
            return self.quoted(self.peek())
        return False

    def quoted(self, quote, opened=False):
        if not opened:
            self.index += 1
        while self.index < len(self.text):
            character = self.peek()
            if character == "\\":
                self.index += 2
            elif character == quote:
                self.index += 1
                return True
            else:
                self.index += 1
        return True


def source_files(root):
    for directory, subdirectories, files in os.walk(root):
        subdirectories[:] = sorted(
            name for name in subdirectories if name not in SKIPPED_DIRECTORIES and not name.startswith(".")
        )
        for name in sorted(files):
            language = LANGUAGES.get(os.path.splitext(name)[1])
            if language:
                yield os.path.relpath(os.path.join(directory, name), root), language


def problems(root):
    for path, language in source_files(root):
        with open(os.path.join(root, path), encoding="utf-8") as handle:
            text = handle.read()
        lines = text.count("\n") + (0 if text.endswith("\n") or not text else 1)
        if lines > LINE_LIMIT:
            yield f"{path} has {lines} lines; the limit is {LINE_LIMIT}. Split it by responsibility."
        scanner = Scanner(text, language)
        scanner.scan()
        for line, comment in scanner.comments:
            directive = ALLOWED_DIRECTIVES.get((path, line))
            if directive and comment.startswith(directive):
                continue
            yield (
                f"{path}:{line}: comments are banned: {comment.strip()[:60]!r}. Say it with a name, a type, "
                "an error message or a test; the reason for a change goes in the commit message."
            )


def main():
    root = sys.argv[1] if len(sys.argv) > 1 else "."
    found = list(problems(root))
    for problem in found:
        print(problem, file=sys.stderr)
    if found:
        sys.exit(1)
    print("Source rules passed: no comments, no file over 1000 lines")


main()
