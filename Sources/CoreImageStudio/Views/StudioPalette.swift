import SwiftUI
import PromptRoomCore

// MARK: - Icon-Harmonized Dark Studio Palette

enum PromptRoomTheme {
    // Neutral Studio Surfaces
    static let canvasBg      = Color(red: 0.086, green: 0.086, blue: 0.098) // #161619 neutral charcoal mat
    static let railBg        = Color(red: 0.110, green: 0.110, blue: 0.125) // #1C1C20 left drawer & right pipeline
    static let cardBg        = Color(red: 0.137, green: 0.137, blue: 0.161) // #232329 pipeline node cards
    static let cardInnerBg   = Color(red: 0.106, green: 0.106, blue: 0.125) // #1B1B20 nested filter blocks & trace box
    static let controlBg     = Color(red: 0.165, green: 0.169, blue: 0.196) // #2A2B32 subtle interactive pills

    // Subtle Warm Paper Hairlines (harmonized with AppIcon cream frame #E5DCCB)
    static let warmPaper     = Color(red: 0.898, green: 0.863, blue: 0.796) // #E5DCCB
    static let hairline      = warmPaper.opacity(0.11)
    static let strongBorder  = warmPaper.opacity(0.18)

    // Typography
    static let textPrimary   = Color(red: 0.957, green: 0.949, blue: 0.933) // #F4F2EE
    static let textSecondary = Color(red: 0.620, green: 0.624, blue: 0.663) // #9E9FA9
    static let textTertiary  = Color(red: 0.447, green: 0.451, blue: 0.494) // #72737E

    // 3+1 Semantic Accents (harmonized with AppIcon-1024.png)
    static let emerald       = Color(red: 0.204, green: 0.827, blue: 0.600) // #34D399 Local / Free MLX Metal
    static let cobalt        = Color(red: 0.310, green: 0.518, blue: 0.910) // #4F84E8 Icon Cobalt primary CTA & sliders
    static let violet        = Color(red: 0.545, green: 0.486, blue: 0.965) // #8B7CF6 Cloud Gemini / Hybrid
    static let sparkleGold   = Color(red: 0.949, green: 0.788, blue: 0.298) // #F2C94C Icon Sparkle Gold (Vision active)
    static let vermilion     = Color(red: 0.910, green: 0.271, blue: 0.173) // #E8452C Icon Vermilion (Rubylith Mask)

    // Neutral Technical Metadata Tags (eliminates badge rainbow)
    static let slateTagBg    = Color(red: 0.184, green: 0.192, blue: 0.231) // #2F313B
    static let slateTagText  = Color(red: 0.784, green: 0.800, blue: 0.847) // #C8CCD8

    static func maskDisplayLabel(for target: String) -> String {
        if target.hasPrefix("!") {
            return "OUTSIDE \(maskDisplayLabel(for: String(target.dropFirst())))"
        }
        if target == "top" { return "SKY" }
        if target == "region" { return "REGION" }
        if target == "depth:map" { return "DEPTH MAP" }
        if target == "depth:near" { return "NEAR" }
        if target == "depth:mid" { return "MID" }
        if target == "depth:far" { return "FAR" }
        if target == "depth:range" { return "DEPTH" }
        if target.hasPrefix("object:") {
            return String(target.dropFirst("object:".count))
                .replacingOccurrences(of: "_", with: " ")
                .uppercased()
        }
        if target.hasPrefix("color:") {
            return String(target.dropFirst("color:".count)).uppercased()
        }
        return target.uppercased()
    }

    static func color(fromHex hex: String) -> Color {
        if let rgb = GeminiImageEditService.parseHexRGB(hex) {
            return Color(red: Double(rgb.r), green: Double(rgb.g), blue: Double(rgb.b))
        }
        return emerald
    }
}
