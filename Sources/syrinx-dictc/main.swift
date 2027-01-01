import Foundation
import SyrinxDictionaryCompiler

guard (3...5).contains(CommandLine.arguments.count) else {
    FileHandle.standardError.write(Data("usage: syrinx-dictc <Mozc's src/data> <output file> [<word pairs from syrinx-train> [<statistics from Training/statistics.cc>]]\n".utf8))
    exit(64)
}
let source = MozcSource(directory: URL(filePath: CommandLine.arguments[1]))
var builder = try source.builder()
if CommandLine.arguments.count > 3 {
    builder.wordPairs = try WordPairFile.read(Data(contentsOf: URL(filePath: CommandLine.arguments[3])))
}
if CommandLine.arguments.count > 4 { builder.statistics = try Data(contentsOf: URL(filePath: CommandLine.arguments[4])) }
let data = builder.build()
try data.write(to: URL(filePath: CommandLine.arguments[2]))
print("\(data.count) bytes")
