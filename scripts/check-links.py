import os
import re
import sys

SKIPPED_DIRECTORIES = {"build", "target"}
LINK = re.compile(r"\[([^\]]+)\]\(([^)\s#]+)(?:#L(\d+))?(?:#[^)\s]*)?\)")
DECLARED = {
    ".swift": r"\b(?:func|var|let|class|struct|enum|protocol|actor|typealias|case)\s+(?:\w+\.)*",
    ".rs": r"\b(?:fn|struct|enum|trait|type|const|static|mod)\s+",
}


def documents(root):
    for directory, subdirectories, files in os.walk(root):
        subdirectories[:] = sorted(
            name for name in subdirectories if name not in SKIPPED_DIRECTORIES and not name.startswith(".")
        )
        for name in sorted(files):
            if name.endswith(".md"):
                yield os.path.join(directory, name)


def read(path):
    with open(path, encoding="utf-8") as handle:
        return handle.read()


def declarations(path, symbol):
    name = re.escape(symbol.strip("`").split("(")[0].split(".")[-1])
    keyword = DECLARED.get(os.path.splitext(path)[1], "")
    pattern = re.compile(r"\binit[?!]?\(" if name == "init" else rf"{keyword}\b{name}\b")
    return [number for number, line in enumerate(read(path).splitlines(), 1) if pattern.search(line)]


def checked(root, document, problems, fix):
    folder = os.path.dirname(document)
    shown = os.path.relpath(document, root)
    text = read(document)

    def link(match):
        symbol, target, line = match.groups()
        path = os.path.normpath(os.path.join(folder, target))
        where = f"{shown}:{text.count(chr(10), 0, match.start()) + 1}"
        if ":" in target:
            return match[0]
        if not os.path.exists(path):
            problems.append(f"{where}: [{symbol}] links to {target}, which does not exist.")
            return match[0]
        if not line:
            return match[0]
        lines = declarations(path, symbol)
        if int(line) in lines:
            return match[0]
        if fix and len(lines) == 1:
            return match[0].replace(f"#L{line})", f"#L{lines[0]})")
        if not lines:
            advice = f"{target} does not declare it. Link the name of one declaration."
        elif len(lines) == 1:
            advice = f"it is on line {lines[0]}. Run make doc-links."
        else:
            advice = f"it is on lines {', '.join(map(str, lines))}. Pick the one the text means."
        problems.append(f"{where}: [{symbol}] is not declared at {target}#L{line}; {advice}")
        return match[0]

    return text, LINK.sub(link, text)


def main():
    fix = "--fix" in sys.argv[1:]
    roots = [argument for argument in sys.argv[1:] if argument != "--fix"]
    root = roots[0] if roots else "."
    problems = []
    for document in documents(root):
        before, after = checked(root, document, problems, fix)
        if after != before:
            with open(document, "w", encoding="utf-8") as handle:
                handle.write(after)
            print(f"Repaired the line links in {os.path.relpath(document, root)}")
    for problem in problems:
        print(problem, file=sys.stderr)
    if problems:
        sys.exit(1)
    print("Doc links passed: every file exists and every line declares the name it links")


main()
