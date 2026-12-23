import SyrinxDictionaryCompiler
import Foundation

guard CommandLine.arguments.count == 3 else {
    FileHandle.standardError.write(Data("usage: syrinx-dictc <Mozc's src/data> <output file>\n".utf8))
    exit(64)
}
let source = MozcSource(directory: URL(filePath: CommandLine.arguments[1]))
let data = try source.builder().build()
try data.write(to: URL(filePath: CommandLine.arguments[2]))
print("\(data.count) bytes")
