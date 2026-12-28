import CoreGraphics

public enum WindowFrameMatcher {
    /// 返回保持 AX 顺序的可见窗口下标。任一方向不是唯一匹配时，整次轮换都不可靠。
    public static func visibleIndices(windows: [CGRect], onScreen: [CGRect]) -> [Int]? {
        var claimed = Set<Int>()
        var visible = [Int]()
        for (index, rect) in windows.enumerated() {
            var matched = false
            for (slot, frame) in onScreen.enumerated() where
                abs(rect.minX - frame.minX) < 2 && abs(rect.minY - frame.minY) < 2 &&
                abs(rect.width - frame.width) < 2 && abs(rect.height - frame.height) < 2 {
                guard !matched, claimed.insert(slot).inserted else { return nil }
                matched = true
            }
            if matched { visible.append(index) }
        }
        return visible
    }
}
