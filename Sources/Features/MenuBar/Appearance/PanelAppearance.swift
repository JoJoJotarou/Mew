import Platform

/// How the hero draws live traffic.
public enum ChartStyle: String, CaseIterable, Sendable, PreferenceValue {
    case dotMatrix
    case curve
    case step
    case mirroredPulse
    case flightArc
}

/// What the panel is made of. The first four are Mew's own, opaque or nearly so; `system`
/// is a bare macOS material (`SystemPanelMaterial`), kept to compare against them.
public enum PanelMaterial: String, CaseIterable, Sendable, PreferenceValue {
    case solid
    case frosted
    case gradient
    case tinted
    case system
}

/// The macOS material the `system` panel material shows: every non-deprecated
/// `NSVisualEffectView.Material`, raw values spelled as AppKit names them.
///
/// Listed from the one that lets the most through to the one that hides the most, so the
/// picker reads as a scale. AppKit documents no opacity for these, so the order is by what
/// each material is for: the nearer its job is to the desktop, the earlier the case.
public enum SystemPanelMaterial: String, CaseIterable, Sendable, PreferenceValue {
    case selection
    case underWindowBackground
    case titlebar
    case headerView
    case sidebar
    case underPageBackground
    case contentBackground
    case menu
    case popover
    case windowBackground
    case sheet
    case hudWindow
    case fullScreenUI
    case toolTip
}

extension PreferenceKey where Value == ChartStyle {
    public static var chartStyle: Self { Self("panel.chartStyle", default: .curve) }
}

extension PreferenceKey where Value == PanelMaterial {
    public static var panelMaterial: Self { Self("panel.material", default: .system) }
}

extension PreferenceKey where Value == SystemPanelMaterial {
    public static var systemPanelMaterial: Self { Self("panel.systemMaterial", default: .windowBackground) }
}

/// How the hero keeps its text legible over a full-bleed chart: fading the chart upward
/// into the text area, or fading upward and dimming dots directly beneath each text block.
public enum HeroTextTreatment: String, CaseIterable, Sendable, PreferenceValue {
    case topFade
    case dimUnderText
}

extension PreferenceKey where Value == HeroTextTreatment {
    public static var heroTextTreatment: Self { Self("panel.heroTextTreatment", default: .topFade) }
}
