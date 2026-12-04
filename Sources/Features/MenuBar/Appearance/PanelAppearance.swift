import Platform

/// How the hero draws live traffic.
public enum ChartStyle: String, CaseIterable, Sendable, PreferenceValue {
    case dotMatrix
    case curve
    case step
    case mirroredPulse
    case flightArc
    /// The dot matrix unmirrored, to compare with `dotMatrix`: one of the two goes.
    case stackedDots
}

/// What the panel is made of. All four are opaque or nearly so; none is glass.
public enum PanelMaterial: String, CaseIterable, Sendable, PreferenceValue {
    case solid
    case frosted
    case gradient
    case tinted
}

extension PreferenceKey where Value == ChartStyle {
    public static var chartStyle: Self { Self("panel.chartStyle", default: .curve) }
}

extension PreferenceKey where Value == PanelMaterial {
    public static var panelMaterial: Self { Self("panel.material", default: .gradient) }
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
