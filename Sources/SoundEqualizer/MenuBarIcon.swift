import AppKit

/// Menu-bar icon (Masood's stacked-cards + note design), converted to a template image so macOS
/// tints it for light/dark menu bars. Embedded as base64 PNG (@1x 18 px, @2x 36 px) because the
/// app bundle is assembled by scripts/build-app.sh without an asset catalog.
/// Source PNGs: Resources/MenuBarIcon.png, Resources/MenuBarIcon@2x.png.
enum MenuBarIcon {
    static let enabled = make(alpha: 1.0)
    static let disabled = make(alpha: 0.45)

    private static let png1x = "iVBORw0KGgoAAAANSUhEUgAAABIAAAASCAYAAABWzo5XAAABY0lEQVR4nK3TvU6VQRAG4OcgGE6ExMLGBmOnhYkFIeEKtLE0sfUGaCyQm7Cxo/IWbOy8ASsrIFCciLEgFkCCAQ6f31KcWZksEBLDJpPZnX3nnb9dbmkNmv0UHuE5Zq7xOcN3/ECPAtMJUPA3ZBNdE6hiphPuUkYDDPECC9eQtGS/8QWHKDmjx5jHKKfcrBz4Pp7gWyYqmAu90JTch55Ktg4HUV6f7FaD5H9kNRONwjg2mcoZTkJ/wMfYH6X7cfiMMtFGGGtvSoALXke5pcFUvZHr/pV6lXvT4yF2sYhPDdE/30q0cwXR3bjfx0ss47PLz2InH1aCpDOZRMFXPMNsus/ShV7hYszboWuGPd7grcnb2gvHPjLN2O18GOE00i6hHwRoF08jaMVXzKlmakP8jKjjiLyFV3iHYxf/qw9cFz7DpmfWr+jDTbJenWuPBngfl0u4l0qAO6nsHn9M/thast/OOgeI9JSjogT69gAAAABJRU5ErkJggg=="
    private static let png2x = "iVBORw0KGgoAAAANSUhEUgAAACQAAAAkCAYAAADhAJiYAAADPklEQVR4nO2Xz0sVURTHP/N8hpb9gAgrbFHtFCLBZQWZRKt2Sv9Bm5atJdu0rkXboEWQO3ftCttEP6AQCssXWRHmjyJTQn3v2eKe45x3vXPfjEYrD1xmmLn3+/2eM+eeewZ2LG5Jznkl4ATQCZSBdRl58GvALFAB6tsRlAjpPuAccMiIyOsIsiYB5oBxYNFgFxbUApwHDgN/CgrxRbUDM8BjXNTyRLhBzFbJi3DkemjDeUTGLgp6lIFbB+aBjwGuoCCd0A5cAXqBNv5NxJR4DfgEPAC++qIsid63AdeBHuAnzqt1cy1iPn6C27EdwDJwC/hsRZUDXhzDbdFHwG9cMq+xhUT0xJSAVpzDu3Fl5LgICnqALPJrRSJApcD8IlbDOeY71cCZBF6cBQaBU7hC2CGCtpNH+smrwBLwHZgARoGnvihrI6RV+H+NkSwvBmSChrYq9zVRHxsK3mye4lVpzMsBFVEygoYMaBlXpUukuRMaavdk2KMlNBSvRTjUmaFQhMZMhPKEWue9MxiTJhJ5MKpyHQtFqCrXolt7yXj+CheJanTFZtuYbwXNFQSxGBr6G8AC6VHTtN3wua2g6S0KUkuA98AFXJvh48dsg9suqBjg7dgbXMvSC9yWZ1mRUq5K6GUf+ZOxDqzgvv0LWd+K+2Q9BvOkmR/bHH0hQZ241qAZgP/ug8GYwp19o8BN4LkhzcKZF26g8XCdx3V0B0nbTt/0+QJwF3iLK3Ca2D8kKoPeulAuKdaMcG8SVMMlVw/hrV8XgG9AP67mqKn4FtL6YgthyJRjWriDyive5JCgERGzB7gMdHnztBcvR8RYjoaE9hdMRQA0ms9k3VVchb1vwLfSLzVw+g2avozlj7a0k8AX4CXpeXeggBDliAWBbrJ3mDZXd8z8/eb+IsXOMd1p3TFBe3F/mVlbX9uHazRG9wyuYc8rSLFnhTNomk/jpN1dDHQCeAg8MQSx+uWf8nWaHDHq8bAsWokAxgpdnqHYwx73pggluG28aDzJGqsCvOo9r3kjtHZdOLpI61XQ9EU/7kjI63HRMSUclhMIb289BvYDl4DTwFFcISxT7O/D5swyrsq/xv3z/SLyt7FjWfYXZQOwPLMlaTAAAAAASUVORK5CYII="

    private static func make(alpha: CGFloat) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let source = NSImage(size: size)
        for encoded in [png1x, png2x] {
            if let data = Data(base64Encoded: encoded), let rep = NSBitmapImageRep(data: data) {
                rep.size = size // points, so the 36 px rep is used on Retina
                source.addRepresentation(rep)
            }
        }
        guard alpha < 1 else {
            source.isTemplate = true
            source.accessibilityDescription = "Sound Equalizer"
            return source
        }

        // Dimmed variant for "EQ off": redraw at reduced opacity (template images honour alpha).
        let dimmed = NSImage(size: size, flipped: false) { rect in
            source.draw(in: rect, from: .zero, operation: .sourceOver, fraction: alpha)
            return true
        }
        dimmed.isTemplate = true
        dimmed.accessibilityDescription = "Sound Equalizer (off)"
        return dimmed
    }
}
