/*
 * Stand-in for libva and libva-drm that loads the system libraries on first use.
 *
 * libmpv must load on machines without VA-API, so FFmpeg links against this
 * instead of the real libraries. vaGetDisplayDRM() is the only way to obtain a
 * VADisplay here; it returns NULL when VA-API is unavailable, which FFmpeg
 * reports as a failed device and mpv answers with software decoding. Every
 * other function needs a display, so it can only run after a successful load.
 */
#include <dlfcn.h>
#include <pthread.h>
#include <stddef.h>

#include <va/va.h>
#include <va/va_drm.h>

#define VA_FUNCTIONS(X) \
    X(vaBeginPicture) \
    X(vaCreateBuffer) \
    X(vaCreateConfig) \
    X(vaCreateContext) \
    X(vaCreateImage) \
    X(vaCreateSurfaces) \
    X(vaDeriveImage) \
    X(vaDestroyBuffer) \
    X(vaDestroyConfig) \
    X(vaDestroyContext) \
    X(vaDestroyImage) \
    X(vaDestroySurfaces) \
    X(vaEndPicture) \
    X(vaErrorStr) \
    X(vaGetImage) \
    X(vaInitialize) \
    X(vaMapBuffer) \
    X(vaMaxNumImageFormats) \
    X(vaMaxNumProfiles) \
    X(vaPutImage) \
    X(vaQueryConfigProfiles) \
    X(vaQueryImageFormats) \
    X(vaQuerySurfaceAttributes) \
    X(vaQueryVendorString) \
    X(vaRenderPicture) \
    X(vaSetDriverName) \
    X(vaSetErrorCallback) \
    X(vaSetInfoCallback) \
    X(vaSyncSurface) \
    X(vaTerminate) \
    X(vaUnmapBuffer)

#define DECLARE_POINTER(name) static __typeof__(name) *p_##name;
VA_FUNCTIONS(DECLARE_POINTER)
DECLARE_POINTER(vaGetDisplayDRM)

static pthread_once_t load_once = PTHREAD_ONCE_INIT;
static int loaded;

/* The handles stay open for good: VA drivers may keep threads and TLS alive. */
static void load(void)
{
    void *va = dlopen("libva.so.2", RTLD_NOW | RTLD_LOCAL);
    void *va_drm = va ? dlopen("libva-drm.so.2", RTLD_NOW | RTLD_LOCAL) : NULL;
    if (!va_drm)
        return;

#define LOAD_FROM(handle, name) \
    p_##name = (__typeof__(p_##name))dlsym(handle, #name); \
    if (!p_##name) \
        return;
#define LOAD_VA(name) LOAD_FROM(va, name)
    VA_FUNCTIONS(LOAD_VA)
    LOAD_FROM(va_drm, vaGetDisplayDRM)

    loaded = 1;
}

VADisplay vaGetDisplayDRM(int fd)
{
    pthread_once(&load_once, load);
    return loaded ? p_vaGetDisplayDRM(fd) : NULL;
}

VAStatus vaBeginPicture(VADisplay dpy, VAContextID context, VASurfaceID render_target)
{
    return p_vaBeginPicture(dpy, context, render_target);
}

VAStatus vaCreateBuffer(VADisplay dpy, VAContextID context, VABufferType type,
                        unsigned int size, unsigned int num_elements, void *data,
                        VABufferID *buf_id)
{
    return p_vaCreateBuffer(dpy, context, type, size, num_elements, data, buf_id);
}

VAStatus vaCreateConfig(VADisplay dpy, VAProfile profile, VAEntrypoint entrypoint,
                        VAConfigAttrib *attrib_list, int num_attribs, VAConfigID *config_id)
{
    return p_vaCreateConfig(dpy, profile, entrypoint, attrib_list, num_attribs, config_id);
}

VAStatus vaCreateContext(VADisplay dpy, VAConfigID config_id, int picture_width,
                         int picture_height, int flag, VASurfaceID *render_targets,
                         int num_render_targets, VAContextID *context)
{
    return p_vaCreateContext(dpy, config_id, picture_width, picture_height, flag,
                             render_targets, num_render_targets, context);
}

VAStatus vaCreateImage(VADisplay dpy, VAImageFormat *format, int width, int height,
                       VAImage *image)
{
    return p_vaCreateImage(dpy, format, width, height, image);
}

VAStatus vaCreateSurfaces(VADisplay dpy, unsigned int format, unsigned int width,
                          unsigned int height, VASurfaceID *surfaces,
                          unsigned int num_surfaces, VASurfaceAttrib *attrib_list,
                          unsigned int num_attribs)
{
    return p_vaCreateSurfaces(dpy, format, width, height, surfaces, num_surfaces,
                              attrib_list, num_attribs);
}

VAStatus vaDeriveImage(VADisplay dpy, VASurfaceID surface, VAImage *image)
{
    return p_vaDeriveImage(dpy, surface, image);
}

VAStatus vaDestroyBuffer(VADisplay dpy, VABufferID buffer_id)
{
    return p_vaDestroyBuffer(dpy, buffer_id);
}

VAStatus vaDestroyConfig(VADisplay dpy, VAConfigID config_id)
{
    return p_vaDestroyConfig(dpy, config_id);
}

VAStatus vaDestroyContext(VADisplay dpy, VAContextID context)
{
    return p_vaDestroyContext(dpy, context);
}

VAStatus vaDestroyImage(VADisplay dpy, VAImageID image)
{
    return p_vaDestroyImage(dpy, image);
}

VAStatus vaDestroySurfaces(VADisplay dpy, VASurfaceID *surfaces, int num_surfaces)
{
    return p_vaDestroySurfaces(dpy, surfaces, num_surfaces);
}

VAStatus vaEndPicture(VADisplay dpy, VAContextID context)
{
    return p_vaEndPicture(dpy, context);
}

const char *vaErrorStr(VAStatus error_status)
{
    return p_vaErrorStr(error_status);
}

VAStatus vaGetImage(VADisplay dpy, VASurfaceID surface, int x, int y,
                    unsigned int width, unsigned int height, VAImageID image)
{
    return p_vaGetImage(dpy, surface, x, y, width, height, image);
}

VAStatus vaInitialize(VADisplay dpy, int *major_version, int *minor_version)
{
    return p_vaInitialize(dpy, major_version, minor_version);
}

VAStatus vaMapBuffer(VADisplay dpy, VABufferID buf_id, void **pbuf)
{
    return p_vaMapBuffer(dpy, buf_id, pbuf);
}

int vaMaxNumImageFormats(VADisplay dpy)
{
    return p_vaMaxNumImageFormats(dpy);
}

int vaMaxNumProfiles(VADisplay dpy)
{
    return p_vaMaxNumProfiles(dpy);
}

VAStatus vaPutImage(VADisplay dpy, VASurfaceID surface, VAImageID image, int src_x,
                    int src_y, unsigned int src_width, unsigned int src_height,
                    int dest_x, int dest_y, unsigned int dest_width,
                    unsigned int dest_height)
{
    return p_vaPutImage(dpy, surface, image, src_x, src_y, src_width, src_height,
                        dest_x, dest_y, dest_width, dest_height);
}

VAStatus vaQueryConfigProfiles(VADisplay dpy, VAProfile *profile_list, int *num_profiles)
{
    return p_vaQueryConfigProfiles(dpy, profile_list, num_profiles);
}

VAStatus vaQueryImageFormats(VADisplay dpy, VAImageFormat *format_list, int *num_formats)
{
    return p_vaQueryImageFormats(dpy, format_list, num_formats);
}

VAStatus vaQuerySurfaceAttributes(VADisplay dpy, VAConfigID config,
                                  VASurfaceAttrib *attrib_list, unsigned int *num_attribs)
{
    return p_vaQuerySurfaceAttributes(dpy, config, attrib_list, num_attribs);
}

const char *vaQueryVendorString(VADisplay dpy)
{
    return p_vaQueryVendorString(dpy);
}

VAStatus vaRenderPicture(VADisplay dpy, VAContextID context, VABufferID *buffers,
                         int num_buffers)
{
    return p_vaRenderPicture(dpy, context, buffers, num_buffers);
}

VAStatus vaSetDriverName(VADisplay dpy, char *driver_name)
{
    return p_vaSetDriverName(dpy, driver_name);
}

VAMessageCallback vaSetErrorCallback(VADisplay dpy, VAMessageCallback callback,
                                     void *user_context)
{
    return p_vaSetErrorCallback(dpy, callback, user_context);
}

VAMessageCallback vaSetInfoCallback(VADisplay dpy, VAMessageCallback callback,
                                    void *user_context)
{
    return p_vaSetInfoCallback(dpy, callback, user_context);
}

VAStatus vaSyncSurface(VADisplay dpy, VASurfaceID render_target)
{
    return p_vaSyncSurface(dpy, render_target);
}

VAStatus vaTerminate(VADisplay dpy)
{
    return p_vaTerminate(dpy);
}

VAStatus vaUnmapBuffer(VADisplay dpy, VABufferID buf_id)
{
    return p_vaUnmapBuffer(dpy, buf_id);
}
