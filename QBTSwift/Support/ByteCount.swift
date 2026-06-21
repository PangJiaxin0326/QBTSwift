enum ByteCount {
    static func saturatingNonNegativeSum<S: Sequence>(_ values: S) -> Int64 where S.Element == Int64 {
        var total: Int64 = 0
        for value in values {
            let component = max(0, value)
            let result = total.addingReportingOverflow(component)
            if result.overflow {
                return Int64.max
            }
            total = result.partialValue
        }
        return total
    }
}
