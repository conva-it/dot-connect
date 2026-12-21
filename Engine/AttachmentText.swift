import Foundation
import PDFKit

// No file paths, URLs, Javascript or rendering. Only selectable page text.
let data = FileHandle.standardInput.readDataToEndOfFile()
guard data.count <= 5*1024*1024, let pdf = PDFDocument(data:data),
      !pdf.isLocked, pdf.allowsCopying, pdf.pageCount <= 1500 else {exit(1)}
var length = 0
for i in 0..<pdf.pageCount {
    autoreleasepool {
        let text = (pdf.page(at:i)?.string ?? "") + "\n"
        let bytes = Data(text.utf8.prefix(524288 - length))
        FileHandle.standardOutput.write(bytes)
        length += bytes.count
    }
    if length >= 524288 { break }
}
