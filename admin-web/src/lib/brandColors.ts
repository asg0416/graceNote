/** Presentation only: keep persisted group colors and historical payloads intact. */
export function displayBrandColor(value: string | null | undefined): string | undefined {
    if (value == null) return undefined;
    const match = /^#([\da-f]{6})([\da-f]{2})?$/i.exec(value);
    if (!match) return value;
    const rgb = [0, 2, 4].map(offset => parseInt(match[1].slice(offset, offset + 2), 16) / 255);
    const [r, g, b] = rgb;
    const max = Math.max(...rgb), min = Math.min(...rgb), delta = max - min;
    if (delta < 0.08) return value;
    const rawHue = max === r ? (g - b) / delta : max === g ? (b - r) / delta + 2 : (r - g) / delta + 4;
    const hue = (rawHue * 60 + 360) % 360;
    if (hue < 235 || hue > 295) return value;
    return (hue < 250 ? '#0d9488' : '#0284c7') + (match[2] || '');
}
