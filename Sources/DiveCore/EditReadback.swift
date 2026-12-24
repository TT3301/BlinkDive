import Foundation
/// Expected result of an insertion or selection replacement. Native AX ranges
/// are UTF-16 offsets; reject a boundary inside a surrogate pair.
public enum EditReadback {
    public static func expected(before: String, selectionLocation: Int, selectionLength: Int, insertion: String) -> String? {
        let units = Array(before.utf16)
        guard selectionLocation >= 0, selectionLength >= 0,
              selectionLocation <= units.count, selectionLength <= units.count - selectionLocation
        else { return nil }
        let end = selectionLocation + selectionLength
        func valid(_ i: Int) -> Bool {
            i == units.count || !(0xDC00...0xDFFF).contains(units[i])
        }
        guard valid(selectionLocation), valid(end) else { return nil }
        return (before as NSString).replacingCharacters(in: NSRange(location: selectionLocation, length: selectionLength), with: insertion)
    }
}
