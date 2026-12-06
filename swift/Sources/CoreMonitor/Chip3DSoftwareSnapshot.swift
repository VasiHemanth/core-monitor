import AppKit
import OpenGL.GL3
import SceneKit

/// Headless sessions can lack a Metal device. Render the same SceneKit scene into
/// a software framebuffer, without requiring a window or display connection.
enum Chip3DSoftwareSnapshot {
    static func render(scene: SCNScene, camera: SCNNode, size: CGSize) throws -> CGImage {
        let attributes: [NSOpenGLPixelFormatAttribute] = [
            UInt32(NSOpenGLPFAOpenGLProfile), UInt32(NSOpenGLProfileVersion3_2Core),
            UInt32(NSOpenGLPFARendererID), UInt32(kCGLRendererGenericFloatID),
            UInt32(NSOpenGLPFAAllowOfflineRenderers), 0
        ]
        guard let format = NSOpenGLPixelFormat(attributes: attributes),
              let context = NSOpenGLContext(format: format, share: nil) else {
            throw Chip3DSnapshot.Failure.noRenderer
        }
        let previous = NSOpenGLContext.current
        context.makeCurrentContext()
        defer {
            if let previous { previous.makeCurrentContext() } else { NSOpenGLContext.clearCurrentContext() }
        }
        let renderer = SCNRenderer(context: context.cglContextObj, options: nil)
        renderer.scene = scene
        renderer.pointOfView = camera

        let width = GLsizei(size.width), height = GLsizei(size.height)
        let target = GLenum(GL_FRAMEBUFFER)
        var framebuffer: GLuint = 0
        glGenFramebuffers(1, &framebuffer)
        glBindFramebuffer(target, framebuffer)
        defer { glDeleteFramebuffers(1, &framebuffer) }
        func attach(_ format: Int32, to attachment: Int32) -> GLuint {
            var buffer: GLuint = 0
            glGenRenderbuffers(1, &buffer)
            glBindRenderbuffer(GLenum(GL_RENDERBUFFER), buffer)
            glRenderbufferStorage(GLenum(GL_RENDERBUFFER), GLenum(format), width, height)
            glFramebufferRenderbuffer(target, GLenum(attachment), GLenum(GL_RENDERBUFFER), buffer)
            return buffer
        }
        var color = attach(GL_RGBA8, to: GL_COLOR_ATTACHMENT0)
        var depth = attach(GL_DEPTH_COMPONENT24, to: GL_DEPTH_ATTACHMENT)
        defer {
            glDeleteRenderbuffers(1, &color)
            glDeleteRenderbuffers(1, &depth)
        }
        guard glCheckFramebufferStatus(target) == GLenum(GL_FRAMEBUFFER_COMPLETE) else {
            throw Chip3DSnapshot.Failure.noRenderer
        }
        glViewport(0, 0, width, height)
        let background = (scene.background.contents as? NSColor)?.usingColorSpace(.sRGB) ?? .black
        glClearColor(Float(background.redComponent), Float(background.greenComponent), Float(background.blueComponent), 1)
        glClear(GLbitfield(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT))
        renderer.render(atTime: 0)
        glBindFramebuffer(target, framebuffer)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width), pixelsHigh: Int(height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: Int(width) * 4, bitsPerPixel: 32), let pixels = bitmap.bitmapData else {
            throw Chip3DSnapshot.Failure.pngEncoding
        }
        glReadPixels(0, 0, width, height, GLenum(GL_RGBA), GLenum(GL_UNSIGNED_BYTE), pixels)
        // OpenGL returns the bottom scanline first.
        let stride = bitmap.bytesPerRow
        var scratch = [UInt8](repeating: 0, count: stride)
        for y in 0..<Int(height) / 2 {
            let a = pixels.advanced(by: y * stride)
            let b = pixels.advanced(by: (Int(height) - 1 - y) * stride)
            memcpy(&scratch, a, stride)
            memcpy(a, b, stride)
            memcpy(b, scratch, stride)
        }
        guard let image = bitmap.cgImage else { throw Chip3DSnapshot.Failure.pngEncoding }
        return image
    }
}
