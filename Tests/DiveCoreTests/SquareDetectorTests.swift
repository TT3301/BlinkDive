import XCTest
@testable import DiveCore

final class SquareDetectorTests: XCTestCase {
    func testScalePaddingEdgesAndAmbiguity() throws {
        let detector = try XCTUnwrap(SquareDetector(query: "Blue Square"))
        let stride = 264
        var image = [UInt8](repeating: 0, count: stride * 64)
        func paint(_ rect: CGRect) {
            for y in Int(rect.minY)..<Int(rect.maxY) {
                for x in Int(rect.minX)..<Int(rect.maxX) {
                    let offset = y * stride + x * 4
                    image[offset] = 235
                    image[offset + 1] = 138
                    image[offset + 2] = 30
                    image[offset + 3] = 255
                }
            }
        }
        func read(_ color: SquareDetector) -> [Label] {
            image.withUnsafeBytes {
                color.detect($0, width: 64, height: 64, stride: stride, windowSize: CGSize(width: 128, height: 128))
            }
        }
        paint(CGRect(x: 5, y: 0, width: 50, height: 6))
        XCTAssertTrue(read(detector).isEmpty)
        paint(CGRect(x: 44, y: 44, width: 20, height: 20))
        XCTAssertEqual(read(detector), [Label("blue square", CGRect(x: 88, y: 88, width: 40, height: 40))])
        for y in 50..<56 {
            for x in 51..<57 {
                image[y * stride + x * 4] = 0
            }
        }
        XCTAssertEqual(read(detector).first?.rect, CGRect(x: 88, y: 88, width: 40, height: 40))
        XCTAssertTrue(read(.red).isEmpty)
        paint(CGRect(x: 0, y: 20, width: 20, height: 20))
        XCTAssertEqual(LabelIndex(read(.blue)).match("blue square", allowSubstring: false), .ambiguous)
    }
}
