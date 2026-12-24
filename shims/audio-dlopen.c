/*
 * Stand-ins for libpulse and libpipewire that load the system libraries on first use.
 *
 * libmpv must load on machines without either sound server, so mpv links
 * against this instead of the real libraries. Calls jump through a pointer that
 * returns 0 until its library has loaded. mpv reads that 0 as a failed
 * connection and moves on to its next audio output.
 *
 * mpv always calls pa_threaded_mainloop_new() before the rest of libpulse, and
 * pw_properties_new() or pw_init() before the rest of libpipewire, so only
 * those load anything.
 */
#ifndef __x86_64__
#error "The jumps below are written for x86-64"
#endif

#include <dlfcn.h>
#include <pthread.h>
#include <stdarg.h>
#include <stddef.h>

#include <pipewire/pipewire.h>
#include <pulse/pulseaudio.h>

#define PULSE_FUNCTIONS(X) \
    X(pa_bytes_to_usec) \
    X(pa_context_connect) \
    X(pa_context_disconnect) \
    X(pa_context_errno) \
    X(pa_context_get_protocol_version) \
    X(pa_context_get_server_protocol_version) \
    X(pa_context_get_sink_info_list) \
    X(pa_context_get_sink_input_info) \
    X(pa_context_get_state) \
    X(pa_context_new) \
    X(pa_context_set_sink_input_mute) \
    X(pa_context_set_sink_input_volume) \
    X(pa_context_set_state_callback) \
    X(pa_context_set_subscribe_callback) \
    X(pa_context_subscribe) \
    X(pa_context_unref) \
    X(pa_cvolume_avg) \
    X(pa_cvolume_set) \
    X(pa_format_info_free) \
    X(pa_format_info_new) \
    X(pa_format_info_set_channel_map) \
    X(pa_format_info_set_channels) \
    X(pa_format_info_set_rate) \
    X(pa_format_info_set_sample_format) \
    X(pa_format_info_valid) \
    X(pa_get_library_version) \
    X(pa_operation_get_state) \
    X(pa_operation_unref) \
    X(pa_proplist_free) \
    X(pa_proplist_new) \
    X(pa_proplist_sets) \
    X(pa_stream_connect_playback) \
    X(pa_stream_cork) \
    X(pa_stream_disconnect) \
    X(pa_stream_flush) \
    X(pa_stream_get_buffer_attr) \
    X(pa_stream_get_index) \
    X(pa_stream_get_latency) \
    X(pa_stream_get_sample_spec) \
    X(pa_stream_get_state) \
    X(pa_stream_get_timing_info) \
    X(pa_stream_is_suspended) \
    X(pa_stream_new_extended) \
    X(pa_stream_set_latency_update_callback) \
    X(pa_stream_set_name) \
    X(pa_stream_set_state_callback) \
    X(pa_stream_set_underflow_callback) \
    X(pa_stream_set_write_callback) \
    X(pa_stream_unref) \
    X(pa_stream_update_timing_info) \
    X(pa_stream_writable_size) \
    X(pa_stream_write) \
    X(pa_strerror) \
    X(pa_threaded_mainloop_free) \
    X(pa_threaded_mainloop_get_api) \
    X(pa_threaded_mainloop_lock) \
    X(pa_threaded_mainloop_signal) \
    X(pa_threaded_mainloop_start) \
    X(pa_threaded_mainloop_stop) \
    X(pa_threaded_mainloop_unlock) \
    X(pa_threaded_mainloop_wait)

#define PIPEWIRE_FUNCTIONS(X) \
    X(pw_context_connect) \
    X(pw_context_destroy) \
    X(pw_context_new) \
    X(pw_core_get_context) \
    X(pw_deinit) \
    X(pw_get_library_version) \
    X(pw_properties_free) \
    X(pw_properties_set) \
    X(pw_properties_setf) \
    X(pw_proxy_destroy) \
    X(pw_stream_add_listener) \
    X(pw_stream_connect) \
    X(pw_stream_dequeue_buffer) \
    X(pw_stream_destroy) \
    X(pw_stream_flush) \
    X(pw_stream_get_nsec) \
    X(pw_stream_get_time_n) \
    X(pw_stream_new) \
    X(pw_stream_queue_buffer) \
    X(pw_stream_set_active) \
    X(pw_stream_set_control) \
    X(pw_stream_state_as_string) \
    X(pw_stream_update_params) \
    X(pw_stream_update_properties) \
    X(pw_thread_loop_destroy) \
    X(pw_thread_loop_get_loop) \
    X(pw_thread_loop_get_time) \
    X(pw_thread_loop_lock) \
    X(pw_thread_loop_new) \
    X(pw_thread_loop_signal) \
    X(pw_thread_loop_start) \
    X(pw_thread_loop_stop) \
    X(pw_thread_loop_timed_wait_full) \
    X(pw_thread_loop_unlock) \
    X(pw_thread_loop_wait)

static void *unavailable(void)
{
    return NULL;
}

/* A jump keeps every argument in place, including those of variadic functions. */
#define DEFINE_JUMP(name) \
    __attribute__((used, visibility("hidden"))) void *p_##name = (void *)unavailable; \
    __asm__(".pushsection .text\n" \
            ".globl " #name "\n" \
            ".hidden " #name "\n" \
            ".type " #name ", @function\n" \
            #name ": jmp *p_" #name "(%rip)\n" \
            ".size " #name ", . - " #name "\n" \
            ".popsection\n");
PULSE_FUNCTIONS(DEFINE_JUMP)
PIPEWIRE_FUNCTIONS(DEFINE_JUMP)

static __typeof__(pa_threaded_mainloop_new) *p_pa_threaded_mainloop_new;
static __typeof__(pw_init) *p_pw_init;
static __typeof__(pw_properties_new) *p_pw_properties_new;

static pthread_once_t pulse_once = PTHREAD_ONCE_INIT;
static pthread_once_t pipewire_once = PTHREAD_ONCE_INIT;

#define REQUIRE(name) \
    if (!dlsym(library, #name)) \
        return;
#define ASSIGN(name) p_##name = dlsym(library, #name);

/* The handles stay open for good: both libraries keep threads and TLS alive. */
static void load_pulse(void)
{
    void *library = dlopen("libpulse.so.0", RTLD_NOW | RTLD_LOCAL);
    if (!library)
        return;
    PULSE_FUNCTIONS(REQUIRE)
    REQUIRE(pa_threaded_mainloop_new)
    PULSE_FUNCTIONS(ASSIGN)
    ASSIGN(pa_threaded_mainloop_new)
}

static void load_pipewire(void)
{
    void *library = dlopen("libpipewire-0.3.so.0", RTLD_NOW | RTLD_LOCAL);
    if (!library)
        return;
    PIPEWIRE_FUNCTIONS(REQUIRE)
    REQUIRE(pw_init)
    REQUIRE(pw_properties_new)
    PIPEWIRE_FUNCTIONS(ASSIGN)
    ASSIGN(pw_init)
    ASSIGN(pw_properties_new)
}

pa_threaded_mainloop *pa_threaded_mainloop_new(void)
{
    pthread_once(&pulse_once, load_pulse);
    return p_pa_threaded_mainloop_new ? p_pa_threaded_mainloop_new() : NULL;
}

void pw_init(int *argc, char **argv[])
{
    pthread_once(&pipewire_once, load_pipewire);
    if (p_pw_init)
        p_pw_init(argc, argv);
}

struct pw_properties *pw_properties_new(const char *key, ...)
{
    pthread_once(&pipewire_once, load_pipewire);
    if (!p_pw_properties_new)
        return NULL;

    struct pw_properties *properties = p_pw_properties_new(NULL, NULL);
    if (!properties)
        return NULL;

    va_list args;
    va_start(args, key);
    while (key) {
        const char *value = va_arg(args, const char *);
        if (value)
            pw_properties_set(properties, key, value);
        key = va_arg(args, const char *);
    }
    va_end(args);
    return properties;
}
