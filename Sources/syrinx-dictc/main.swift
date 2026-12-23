import Foundation
import SyrinxDictionaryCompiler

guard (3...4).contains(CommandLine.arguments.count) else {
    FileHandle.standardError.write(Data("usage: syrinx-dictc <Mozc's src/data> <output file> [<word pairs from syrinx-train>]\n".utf8))
    exit(64)
}
let source = MozcSource(directory: URL(filePath: CommandLine.arguments[1]))
var builder = try source.builder()
if CommandLine.arguments.count == 4 {
    builder.wordPairs = try WordPairFile.read(Data(contentsOf: URL(filePath: CommandLine.arguments[3])))
}
let data = builder.build()
try data.write(to: URL(filePath: CommandLine.arguments[2]))
print("\(data.count) bytes")
