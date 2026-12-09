import Foundation

func formattedNumber(_ value: Double, fractionDigits: Int, minimumFractionDigits: Int? = nil) -> String {
    let formatter = NumberFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.numberStyle = .decimal
    formatter.usesGroupingSeparator = true
    formatter.groupingSeparator = " "
    formatter.groupingSize = 3
    formatter.secondaryGroupingSize = 3
    formatter.decimalSeparator = "."
    formatter.minimumFractionDigits = minimumFractionDigits ?? fractionDigits
    formatter.maximumFractionDigits = fractionDigits
    return formatter.string(from: NSNumber(value: value)) ?? String(value)
}

func quotaPercent(_ value: Double) -> String {
    let amount = formattedNumber(value, fractionDigits: 2, minimumFractionDigits: 0)
    if value > 0, amount == "0" { return "<0.01%" }
    if value < 100, amount == "100" { return ">99.99%" }
    return amount + "%"
}
