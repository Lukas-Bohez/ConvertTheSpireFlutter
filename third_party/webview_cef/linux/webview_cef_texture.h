#ifndef WEBVIEW_CEF_TEXTURE_H_
#define WEBVIEW_CEF_TEXTURE_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

#include "webview_cef_frame_buffer.h"

struct WebviewCefTexture{
    FlPixelBufferTexture parent_instance;
    // GObject zeroes this struct and runs no constructors: made in init, gone
    // in finalize.
    WebviewCefFrameBuffer *frames;
};

struct WebviewCefTextureClass{
    FlPixelBufferTextureClass parent_class;
};

G_DEFINE_TYPE(WebviewCefTexture,
              webview_cef_texture,
              fl_pixel_buffer_texture_get_type())

#define WEBVIEW_CEF_TEXTURE(obj) \
    (G_TYPE_CHECK_INSTANCE_CAST((obj), webview_cef_texture_get_type(), WebviewCefTexture))

// Called on Flutter's render thread, which reads the pixels after this
// returns: see WebviewCefFrameBuffer.
static gboolean webview_cef_texture_copy_pixels(FlPixelBufferTexture *texture,
                                                const uint8_t **out_buffer,
                                                uint32_t *width,
                                                uint32_t *height,
                                                GError **error) {
    *out_buffer = WEBVIEW_CEF_TEXTURE(texture)->frames->Read(width, height);
    return TRUE;
}

static WebviewCefTexture* webview_cef_texture_new(){
    return WEBVIEW_CEF_TEXTURE(g_object_new(webview_cef_texture_get_type(), nullptr));
}

static void webview_cef_texture_finalize(GObject *object)
{
    delete WEBVIEW_CEF_TEXTURE(object)->frames;
    G_OBJECT_CLASS(webview_cef_texture_parent_class)->finalize(object);
}

static void webview_cef_texture_class_init(WebviewCefTextureClass *klass)
{
    FL_PIXEL_BUFFER_TEXTURE_CLASS(klass)->copy_pixels = webview_cef_texture_copy_pixels;
    G_OBJECT_CLASS(klass)->finalize = webview_cef_texture_finalize;
}

static void webview_cef_texture_init(WebviewCefTexture *self)
{
    self->frames = new WebviewCefFrameBuffer();
}


#endif // WEBVIEW_CEF_TEXTURE_H_
