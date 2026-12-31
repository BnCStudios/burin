// Contract tests for Linux Wayland clipboard reads, shm allocation, double buffering and frame pacing.
// Runs directly on Linux via `zig build test-linux-wayland` and `zig build audit`.

#define BURIN_LINUX_HOST_NO_MAIN
#define BURIN_LINUX_SEPARATE_TUS
#include "burin_wayland.c"

#define CHECK(expr) do { \
    if (!(expr)) { \
        fprintf(stderr, "burin-linux-wayland-test FAIL (%s:%d): %s\n", __FILE__, __LINE__, #expr); \
        abort(); \
    } \
} while (0)
#include <stdarg.h>

/* Minimal Burin C-API stubs so this Wayland host contract test links standalone without libburin.a. */
BurinHandle *burin_kernel_create(uint32_t width, uint32_t height) {
    (void)width;
    (void)height;
    return NULL;
}
uint32_t burin_kernel_step(BurinHandle *handle, uint64_t dt_ns) {
    (void)handle;
    (void)dt_ns;
    return 0;
}
uint64_t burin_kernel_rasterize_bgra_premul(
    BurinHandle *handle,
    uint8_t     *out_bgra,
    uint32_t     width,
    uint32_t     height,
    float        scale_factor
) {
    (void)handle;
    (void)out_bgra;
    (void)width;
    (void)height;
    (void)scale_factor;
    return 0;
}
void burin_kernel_destroy(BurinHandle *handle) {
    (void)handle;
}
const BurinInstance *burin_kernel_draw_list_ptr(BurinHandle *handle) {
    (void)handle;
    return NULL;
}
const uint8_t *burin_image_atlas_pixels_rgba(
    const BurinImageAtlasHandle *atlas,
    uint32_t                    *out_width,
    uint32_t                    *out_height,
    uint32_t                    *out_generation
) {
    (void)atlas;
    (void)out_width;
    (void)out_height;
    (void)out_generation;
    return NULL;
}
uint64_t burin_rasterize_instances_bgra_premul_with_atlases(
    const BurinInstance         *instances_ptr,
    uint32_t                     instance_count,
    const BurinAtlasHandle      *atlas,
    const BurinImageAtlasHandle *images,
    uint8_t                     *out_bgra,
    uint32_t                     width,
    uint32_t                     height,
    float                        scale_factor,
    float                        clear_r,
    float                        clear_g,
    float                        clear_b,
    float                        clear_a
) {
    (void)instances_ptr;
    (void)instance_count;
    (void)atlas;
    (void)images;
    (void)out_bgra;
    (void)width;
    (void)height;
    (void)scale_factor;
    (void)clear_r;
    (void)clear_g;
    (void)clear_b;
    (void)clear_a;
    return 0;
}
int burin_atlas_load_ttf_slice(
    BurinAtlasHandle *atlas,
    uint8_t           weight,
    const uint8_t    *bytes,
    uint32_t          len
) {
    (void)atlas;
    (void)weight;
    (void)bytes;
    (void)len;
    return -1;
}

static int is_fd_closed(int fd) {
    return fcntl(fd, F_GETFD) == -1 && errno == EBADF;
}

/* Mock Wayland proxy marshal hooks: buffer allocation failures, and what a surface was sent. */
#define MOCK_SURFACE ((struct wl_surface *)0x2000U)
static struct wl_interface g_mock_shm_pool_iface;
static struct wl_interface g_mock_buffer_iface;
static struct wl_interface g_mock_callback_iface;
static int g_mock_pool_fail = 0;
static int g_mock_buf_fail = 0;
static int g_mock_pool_destroys = 0;
static int g_mock_buf_destroys = 0;
static int g_mock_commits = 0;
static int g_mock_frame_requests = 0;
static int g_mock_proxy_destroys = 0;
static struct wl_buffer *g_mock_attached = NULL;
static uintptr_t g_mock_next_ptr = 0x10000U;

static uint32_t mock_proxy_get_version(struct wl_proxy *p) {
    (void)p;
    return 1U;
}

static struct wl_proxy *mock_proxy_marshal_flags(
    struct wl_proxy            *proxy,
    uint32_t                    opcode,
    const struct wl_interface  *interface,
    uint32_t                    version,
    uint32_t                    flags,
    ...
) {
    (void)version;
    if (interface == &g_mock_shm_pool_iface) {
        if (g_mock_pool_fail) return NULL;
        g_mock_next_ptr += 16U;
        return (struct wl_proxy *)g_mock_next_ptr;
    }
    if (interface == &g_mock_buffer_iface) {
        if (g_mock_buf_fail) return NULL;
        g_mock_next_ptr += 16U;
        return (struct wl_proxy *)g_mock_next_ptr;
    }
    if (interface == &g_mock_callback_iface) {
        CHECK(proxy == (struct wl_proxy *)MOCK_SURFACE && opcode == 3U);
        g_mock_frame_requests += 1;
        g_mock_next_ptr += 16U;
        return (struct wl_proxy *)g_mock_next_ptr;
    }
    if (flags & WL_MARSHAL_FLAG_DESTROY) {
        if (opcode == 1U) g_mock_pool_destroys += 1;
        if (opcode == 0U && proxy != (struct wl_proxy *)MOCK_SURFACE) g_mock_buf_destroys += 1;
    } else if (proxy == (struct wl_proxy *)MOCK_SURFACE) {
        if (opcode == 1U) {
            va_list args;
            va_start(args, flags);
            g_mock_attached = va_arg(args, struct wl_buffer *);
            va_end(args);
        }
        if (opcode == 6U) g_mock_commits += 1;
    }
    return NULL;
}

static void mock_proxy_destroy(struct wl_proxy *p) {
    (void)p;
    g_mock_proxy_destroys += 1;
}

static int mock_proxy_add_listener(struct wl_proxy *p, void (**listener)(void), void *data) {
    (void)p;
    (void)listener;
    (void)data;
    return 0;
}

static int mock_display_get_fd(struct wl_display *d) {
    (void)d;
    return -1;
}

static void install_mock_wayland(void) {
    memset(&g_wl, 0, sizeof(g_wl));
    memset(&g_wl_api, 0, sizeof(g_wl_api));
    memset(&g_callbacks, 0, sizeof(g_callbacks));
    g_wl.display = (struct wl_display *)0x1200U;
    g_wl.shm = (struct wl_shm *)0x1234U;
    g_wl_api.shm_pool_iface = &g_mock_shm_pool_iface;
    g_wl_api.buffer_iface = &g_mock_buffer_iface;
    g_wl_api.callback_iface = &g_mock_callback_iface;
    g_wl_api.proxy_get_version = mock_proxy_get_version;
    g_wl_api.proxy_marshal_flags = mock_proxy_marshal_flags;
    g_wl_api.proxy_destroy = mock_proxy_destroy;
    g_wl_api.proxy_add_listener = mock_proxy_add_listener;
    g_wl_api.display_get_fd = mock_display_get_fd;
    g_mock_pool_fail = 0;
    g_mock_buf_fail = 0;
    g_mock_commits = 0;
    g_mock_frame_requests = 0;
    g_mock_attached = NULL;
}

static uint8_t g_shade = 0;
static int g_paint_calls = 0;

static void paint_shade(
    void *user, uint32_t surface_id, uint8_t *out, uint32_t w, uint32_t h, float scale, int focused, int low_power
) {
    (void)user; (void)surface_id; (void)scale; (void)focused; (void)low_power;
    g_paint_calls += 1;
    memset(out, g_shade, (size_t)w * h * 4U);
}

static void test_clipboard_nonblocking_fast_and_utf8_cap(void) {
    int fds[2];
    CHECK(pipe(fds) == 0);
    g_clipboard_len = 0;
    CHECK(clipboard_read_start_fd(fds[0], 1000ULL, 250ULL) == 0);

    /* Nonblocking step before provider writes must return PENDING immediately without blocking. */
    CHECK(clipboard_read_step(1010ULL) == CLIPBOARD_READ_PENDING);
    CHECK(g_wl.clip_read.active == 1);

    const char *msg = "hello burin wayland";
    CHECK(write(fds[1], msg, strlen(msg)) == (ssize_t)strlen(msg));
    close(fds[1]);

    CHECK(clipboard_read_step(1020ULL) == CLIPBOARD_READ_COMPLETE);
    CHECK(g_wl.clip_read.active == 0);
    CHECK(is_fd_closed(fds[0]));

    uint8_t out[64];
    size_t got = burin_linux_get_clipboard_utf8(out, sizeof(out));
    CHECK(got == strlen(msg));
    CHECK(memcmp(out, msg, got) == 0);

    /* Oversized payload with a 3-byte UTF-8 sequence straddling the 4096-byte cap. */
    CHECK(pipe(fds) == 0);
    g_clipboard_len = 0;
    CHECK(clipboard_read_start_fd(fds[0], 2000ULL, 250ULL) == 0);
    uint8_t big[BURIN_LINUX_CLIPBOARD_MAX_BYTES + 16];
    memset(big, 'a', sizeof(big));
    big[BURIN_LINUX_CLIPBOARD_MAX_BYTES - 1] = 0xE2U; /* Lead byte of U+2014 em-dash at boundary */
    big[BURIN_LINUX_CLIPBOARD_MAX_BYTES]     = 0x80U;
    big[BURIN_LINUX_CLIPBOARD_MAX_BYTES + 1] = 0x94U;
    CHECK(write(fds[1], big, sizeof(big)) == (ssize_t)sizeof(big));
    close(fds[1]);

    CHECK(clipboard_read_step(2005ULL) == CLIPBOARD_READ_COMPLETE);
    CHECK(g_wl.clip_read.active == 0);
    CHECK(is_fd_closed(fds[0]));
    CHECK(g_clipboard_len == BURIN_LINUX_CLIPBOARD_MAX_BYTES - 1);
}

static void test_clipboard_overall_deadline_and_cancel(void) {
    int fds[2];
    CHECK(pipe(fds) == 0);
    g_clipboard_len = 0;
    CHECK(clipboard_read_start_fd(fds[0], 5000ULL, 250ULL) == 0);

    /* Slow trickling provider: 1 byte every 100 ms, never closing the pipe.
     * Overall deadline (5250 ms) must fire without being reset by trickled bytes. */
    CHECK(write(fds[1], "A", 1) == 1);
    CHECK(clipboard_read_step(5100ULL) == CLIPBOARD_READ_PENDING);
    CHECK(write(fds[1], "B", 1) == 1);
    CHECK(clipboard_read_step(5200ULL) == CLIPBOARD_READ_PENDING);
    CHECK(write(fds[1], "C", 1) == 1);
    CHECK(clipboard_read_step(5250ULL) == CLIPBOARD_READ_TIMEOUT);
    CHECK(g_wl.clip_read.active == 0);
    CHECK(is_fd_closed(fds[0]));
    CHECK(g_clipboard_len == 3);
    CHECK(memcmp(g_clipboard_utf8, "ABC", 3) == 0);
    close(fds[1]);

    /* Local burin_linux_set_clipboard_utf8 must cancel any in-flight remote read and close its fd. */
    CHECK(pipe(fds) == 0);
    CHECK(clipboard_read_start_fd(fds[0], 6000ULL, 250ULL) == 0);
    CHECK(burin_linux_set_clipboard_utf8((const uint8_t *)"local", 5) == BURIN_LINUX_OK);
    CHECK(g_wl.clip_read.active == 0);
    CHECK(is_fd_closed(fds[0]));
    CHECK(g_clipboard_len == 5);
    CHECK(memcmp(g_clipboard_utf8, "local", 5) == 0);
    close(fds[1]);

    /* One-shot burin_linux_get_clipboard_utf8 waits up to remaining deadline when data is pending,
     * completing cleanly on timeout without blocking indefinitely. */
    CHECK(pipe(fds) == 0);
    g_clipboard_len = 0;
    CHECK(clipboard_read_start_fd(fds[0], burin_monotonic_now_ms(), 30ULL) == 0);
    CHECK(write(fds[1], "pending-ok", 10) == 10);
    uint8_t got_buf[32];
    size_t got_n = burin_linux_get_clipboard_utf8(got_buf, sizeof(got_buf));
    CHECK(got_n == 10);
    CHECK(memcmp(got_buf, "pending-ok", 10) == 0);
    CHECK(g_wl.clip_read.active == 0);
    CHECK(is_fd_closed(fds[0]));
    close(fds[1]);
}

static void test_shm_allocation_hardening_and_recovery(void) {
    /* 1. Direct memfd / shm_open allocation sets FD_CLOEXEC and sizes cleanly. */
    int fd = create_wayland_shm_fd(4096U);
    CHECK(fd >= 0);
    int fd_flags = fcntl(fd, F_GETFD);
    CHECK(fd_flags >= 0 && (fd_flags & FD_CLOEXEC) != 0);
    struct stat st;
    CHECK(fstat(fd, &st) == 0 && (size_t)st.st_size == 4096U);
    close(fd);

    /* 2. Randomized shm_open fallback succeeds and immediately unlinks (no predictable PID file). */
    int sfd = create_shm_fd_via_shm_open(4096U);
    CHECK(sfd >= 0);
    fd_flags = fcntl(sfd, F_GETFD);
    CHECK(fd_flags >= 0 && (fd_flags & FD_CLOEXEC) != 0);
    CHECK(fstat(sfd, &st) == 0 && (size_t)st.st_size == 4096U);
    close(sfd);

    /* 3. Invalid sizes rejected before touching OS resources. */
    CHECK(create_wayland_shm_fd(0U) == -1);
    CHECK(create_wayland_shm_fd((size_t)INT32_MAX + 1U) == -1);

    /* 4. A failed wl_shm_create_pool / wl_shm_pool_create_buffer leaks nothing, and a failed resize
     *    keeps the framebuffers the slot already has. */
    install_mock_wayland();
    LinuxSurfaceSlot slot;
    memset(&slot, 0, sizeof(slot));
    slot.surface_id = 1U;
    slot.width = 64U;
    slot.height = 32U;
    LinuxShmBuffer *buf = NULL;
    int next_fd = dup(0);
    CHECK(next_fd >= 0);
    close(next_fd);

    g_mock_pool_fail = 1;
    CHECK(acquire_slot_buffer(&slot, &buf) == ACQUIRE_BUFFER_FAILED);
    CHECK(buf == NULL && slot.buffers[0] == NULL && slot.buffers[1] == NULL);
    CHECK(is_fd_closed(next_fd));

    g_mock_pool_fail = 0;
    g_mock_buf_fail = 1;
    int prev_pool_destroys = g_mock_pool_destroys;
    CHECK(acquire_slot_buffer(&slot, &buf) == ACQUIRE_BUFFER_FAILED);
    CHECK(g_mock_pool_destroys == prev_pool_destroys + 1);
    CHECK(slot.buffers[0] == NULL && slot.buffers[1] == NULL);
    CHECK(is_fd_closed(next_fd));

    /* Normal startup succeeds. */
    g_mock_buf_fail = 0;
    g_callbacks.on_frame = paint_shade;
    slot.alive = 1;
    slot.visible = 1;
    slot.wl_surf = MOCK_SURFACE;
    slot.needs_redraw = 1;
    CHECK(render_and_present_wayland_slot(&slot) == BURIN_LINUX_OK);
    LinuxShmBuffer *orig = slot.front;
    CHECK(orig != NULL && orig->fd >= 0 && orig->data != NULL && orig->bytes == 64U * 32U * 4U);
    CHECK(orig->width == 64U && orig->height == 32U);
    int orig_fd = orig->fd;

    /* A failed resize falls back to the old size instead of ending the host loop. */
    slot.width = 128U;
    slot.height = 64U;
    slot.needs_redraw = 1;
    cancel_frame_callback(&slot);
    g_mock_buf_fail = 1;
    CHECK(render_and_present_wayland_slot(&slot) == BURIN_LINUX_OK);
    CHECK(slot.width == 64U && slot.height == 32U && slot.needs_redraw == 0);
    CHECK(slot.front == orig && !is_fd_closed(orig_fd));

    /* With only one buffer to be had, frames wait for it rather than writing into it. */
    slot.needs_redraw = 1;
    CHECK(render_and_present_wayland_slot(&slot) == BURIN_LINUX_OK);
    CHECK(g_mock_commits == 1 && slot.needs_redraw == 1);
    buffer_release(orig, orig->wl_buf);
    CHECK(render_and_present_wayland_slot(&slot) == BURIN_LINUX_OK);
    CHECK(g_mock_commits == 2 && slot.front == orig && slot.needs_redraw == 0);

    g_mock_buf_fail = 0;
    release_surface_wayland_resources(&slot);
    CHECK(is_fd_closed(orig_fd));
    CHECK(slot.buffers[0] == NULL && slot.buffers[1] == NULL && slot.front == NULL && slot.frame_cb == NULL);
    memset(&g_callbacks, 0, sizeof(g_callbacks));
}

static LinuxSurfaceSlot *open_mock_surface(void) {
    install_mock_wayland();
    g_callbacks.on_frame = paint_shade;
    g_paint_calls = 0;
    BurinDesktopSurfaceConfig cfg;
    memset(&cfg, 0, sizeof(cfg));
    cfg.width = 16U;
    cfg.height = 8U;
    cfg.backdrop_material = BURIN_MATERIAL_LINUX_XDG_BLUR;
    CHECK(burin_linux_create_surface_window(1U, &cfg) == BURIN_LINUX_OK);
    LinuxSurfaceSlot *slot = find_surface(1U);
    CHECK(slot != NULL);
    slot->wl_surf = MOCK_SURFACE;
    slot->configured = 1;
    return slot;
}

static void close_mock_surface(void) {
    CHECK(burin_linux_destroy_surface_window(1U) == BURIN_LINUX_OK);
    memset(&g_callbacks, 0, sizeof(g_callbacks));
}

/* Paints `shade` and presents it, as a redraw pass after the previous frame was shown. */
static void present_shade(LinuxSurfaceSlot *slot, uint8_t shade) {
    if (slot->frame_cb) surface_frame_done(slot, slot->frame_cb, 0U);
    g_shade = shade;
    slot->needs_redraw = 1;
    CHECK(redraw_dirty_wayland_surfaces() == BURIN_LINUX_OK);
}

static void test_buffers_alternate_and_wait_for_release(void) {
    LinuxSurfaceSlot *slot = open_mock_surface();
    present_shade(slot, 1U);
    LinuxShmBuffer *a = slot->front;
    CHECK(a != NULL && a->busy == 1 && g_mock_attached == a->wl_buf && a->data[0] == 1U);

    /* The next frame goes to the other buffer and leaves the one being read alone. */
    present_shade(slot, 2U);
    LinuxShmBuffer *b = slot->front;
    CHECK(b != NULL && b != a && b->busy == 1 && g_mock_attached == b->wl_buf);
    CHECK(a->data[0] == 1U && b->data[0] == 2U);
    CHECK(g_mock_commits == 2);

    /* Both busy: nothing is painted or committed, and the frame stays wanted. */
    present_shade(slot, 3U);
    CHECK(g_mock_commits == 2 && g_paint_calls == 2);
    CHECK(slot->needs_redraw == 1 && slot->frame_cb == NULL);
    CHECK(a->data[0] == 1U && b->data[0] == 2U);

    /* A release clears that buffer only, and the next pass presents the deferred frame in it. */
    buffer_release(a, a->wl_buf);
    CHECK(a->busy == 0 && b->busy == 1);
    CHECK(redraw_dirty_wayland_surfaces() == BURIN_LINUX_OK);
    CHECK(g_mock_commits == 3 && slot->front == a && a->busy == 1 && a->data[0] == 3U);
    CHECK(slot->needs_redraw == 0 && b->data[0] == 2U);

    buffer_release(b, b->wl_buf);
    present_shade(slot, 4U);
    CHECK(slot->front == b && a->data[0] == 3U && b->data[0] == 4U);
    close_mock_surface();
}

static void test_resize_keeps_busy_buffers_until_release(void) {
    LinuxSurfaceSlot *slot = open_mock_surface();
    present_shade(slot, 1U);
    LinuxShmBuffer *a = slot->front;
    present_shade(slot, 2U);
    LinuxShmBuffer *b = slot->front;
    int a_fd = a->fd;
    int b_fd = b->fd;

    /* Neither old buffer is free, yet the resized frame is presented at once in a new one. */
    slot->width = 32U;
    int destroys = g_mock_buf_destroys;
    present_shade(slot, 3U);
    CHECK(slot->front->width == 32U && slot->front->data[0] == 3U && g_mock_commits == 3);
    CHECK(slot->retired == a && !is_fd_closed(a_fd) && a->data[0] == 1U);
    present_shade(slot, 4U);
    CHECK(slot->front->width == 32U && slot->front->data[0] == 4U && g_mock_commits == 4);
    CHECK(slot->retired == b && b->next_retired == a && g_mock_buf_destroys == destroys);

    /* Released in either order, each goes exactly once. */
    buffer_release(a, a->wl_buf);
    CHECK(is_fd_closed(a_fd) && slot->retired == b && b->next_retired == NULL);
    CHECK(g_mock_buf_destroys == destroys + 1);

    /* One still held when the surface goes is freed with it. */
    close_mock_surface();
    CHECK(is_fd_closed(b_fd) && g_mock_buf_destroys == destroys + 4);
}

static void test_frame_callback_coalesces_presents(void) {
    LinuxSurfaceSlot *slot = open_mock_surface();
    present_shade(slot, 1U);
    struct wl_callback *cb = slot->frame_cb;
    CHECK(cb != NULL && g_mock_frame_requests == 1 && g_mock_commits == 1);

    /* Any number of redraws before the frame is shown become one, with the latest content. */
    for (uint8_t i = 2U; i < 10U; ++i) {
        g_shade = i;
        slot->needs_redraw = 1;
        CHECK(redraw_dirty_wayland_surfaces() == BURIN_LINUX_OK);
    }
    CHECK(burin_linux_show_surface_window(1U, 1) == BURIN_LINUX_OK);
    CHECK(g_mock_commits == 1 && g_paint_calls == 1 && slot->needs_redraw == 1);
    int destroys = g_mock_proxy_destroys;
    surface_frame_done(slot, cb, 0U);
    CHECK(slot->frame_cb == NULL && g_mock_proxy_destroys == destroys + 1);
    CHECK(redraw_dirty_wayland_surfaces() == BURIN_LINUX_OK);
    CHECK(g_mock_commits == 2 && g_mock_frame_requests == 2 && slot->front->data[0] == 9U);

    /* A configure is answered without waiting for the pending frame. */
    buffer_release(slot->buffers[0], slot->buffers[0]->wl_buf);
    cb = slot->frame_cb;
    destroys = g_mock_proxy_destroys;
    slot->width = 24U;
    xdg_surface_configure(slot, (struct xdg_surface *)0x2100U, 1U);
    CHECK(g_mock_commits == 3 && slot->front->width == 24U && slot->needs_redraw == 0);
    CHECK(slot->frame_cb != NULL && slot->frame_cb != cb && g_mock_proxy_destroys == destroys + 1);

    /* Hiding and destroying drop the pending callback. */
    CHECK(burin_linux_show_surface_window(1U, 0) == BURIN_LINUX_OK);
    CHECK(slot->frame_cb == NULL && g_mock_attached == NULL && g_mock_proxy_destroys == destroys + 2);
    CHECK(burin_linux_show_surface_window(1U, 1) == BURIN_LINUX_OK);
    xdg_surface_configure(slot, (struct xdg_surface *)0x2100U, 2U);
    CHECK(slot->frame_cb != NULL);
    close_mock_surface();
    CHECK(slot->frame_cb == NULL && g_mock_proxy_destroys == destroys + 3);
}

static int g_moves = 0;
static void count_moves(
    void *user, uint32_t surface_id, uint8_t kind, uint8_t mods, float x, float y,
    float dx, float dy, uint32_t key, const uint8_t *utf8, uint8_t utf8_len
) {
    (void)user; (void)mods; (void)y; (void)dx; (void)dy; (void)key; (void)utf8; (void)utf8_len;
    CHECK(surface_id == 1U && kind == BURIN_INPUT_POINTER_MOVE && x == 3.0f);
    g_moves += 1;
}

static void test_pointer_motion_presents_only_changes(void) {
    LinuxSurfaceSlot *slot = open_mock_surface();
    g_callbacks.on_input = count_moves;
    g_wl.pointer_surface_id = 1U;
    g_moves = 0;

    /* Without on_frame, motion reaches on_input at once and leaves the surface clean. */
    g_callbacks.on_frame = NULL;
    slot->needs_redraw = 0;
    pointer_motion(NULL, NULL, 0U, 3 * 256, 0);
    CHECK(g_moves == 1 && slot->needs_redraw == 0);
    CHECK(redraw_dirty_wayland_surfaces() == BURIN_LINUX_OK);
    CHECK(g_mock_commits == 0);
    g_wl.pointer_moved = 0;

    g_callbacks.on_frame = paint_shade;
    present_shade(slot, 1U);
    surface_frame_done(slot, slot->frame_cb, 0U);
    LinuxShmBuffer *front = slot->front;
    buffer_release(front, front->wl_buf);

    /* Soon after a frame, on_frame is not asked again until the check is due. */
    slot->last_frame_ms = burin_monotonic_now_ms() + 100000ULL;
    uint64_t due_ms = slot->last_frame_ms + BURIN_LINUX_MOTION_CHECK_MS;
    pointer_motion(NULL, NULL, 0U, 3 * 256, 0);
    CHECK(g_moves == 2 && slot->needs_redraw == 0);
    schedule_frame_checks(due_ms - 5ULL);
    CHECK(g_wl.pointer_moved == 0 && slot->check_due_ms == due_ms);
    CHECK(postponed_check_wait_ms(due_ms - 5ULL) == 5 && postponed_check_wait_ms(due_ms + 1ULL) == 0);
    CHECK(redraw_dirty_wayland_surfaces() == BURIN_LINUX_OK);
    CHECK(g_paint_calls == 1 && slot->needs_check == 1);

    /* Once due, it is asked, and an unchanged picture is not committed. */
    pointer_motion(NULL, NULL, 0U, 3 * 256, 0);
    schedule_frame_checks(due_ms);
    CHECK(slot->check_due_ms == 0 && postponed_check_wait_ms(due_ms) == -1);
    CHECK(redraw_dirty_wayland_surfaces() == BURIN_LINUX_OK);
    CHECK(g_paint_calls == 2 && g_mock_commits == 1 && slot->front == front);
    CHECK(slot->needs_check == 0 && slot->frame_cb == NULL);

    /* A dispatch without motion, such as an embedder's wake, is checked at once; a change is shown. */
    g_shade = 2U;
    schedule_frame_checks(0ULL);
    CHECK(redraw_dirty_wayland_surfaces() == BURIN_LINUX_OK);
    CHECK(g_mock_commits == 2 && slot->front != front && slot->front->data[0] == 2U);

    /* An explicit redraw is committed even when the pixels are the same. */
    present_shade(slot, 2U);
    CHECK(g_mock_commits == 3);
    close_mock_surface();
}

static void paint_one_byte(
    void *user, uint32_t surface_id, uint8_t *out, uint32_t w, uint32_t h, float scale, int focused, int low_power
) {
    (void)user; (void)surface_id; (void)w; (void)h; (void)scale; (void)focused; (void)low_power;
    out[g_paint_calls++] = 0xEEU;
}

static void test_on_frame_starts_from_last_presented_pixels(void) {
    LinuxSurfaceSlot *slot = open_mock_surface();
    present_shade(slot, 7U);
    g_callbacks.on_frame = paint_one_byte;
    g_paint_calls = 0;
    present_shade(slot, 0U);
    CHECK(slot->front->data[0] == 0xEEU && slot->front->data[1] == 7U);
    for (size_t i = 0; i < 2; ++i) slot->buffers[i]->busy = 0;
    present_shade(slot, 0U);
    CHECK(slot->front->data[0] == 0xEEU && slot->front->data[1] == 0xEEU && slot->front->data[2] == 7U);
    close_mock_surface();
}

static void test_image_atlas_setter_rejects_without_side_effects(void) {
    memset(&g_wl, 0, sizeof(g_wl));
    BurinDesktopSurfaceConfig cfg;
    memset(&cfg, 0, sizeof(cfg));
    cfg.width = 16U;
    cfg.height = 8U;
    CHECK(burin_linux_create_surface_window(7U, &cfg) == BURIN_LINUX_OK);
    LinuxSurfaceSlot *slot = find_surface(7U);
    CHECK(slot != NULL);
    uint64_t epoch = slot->image_atlas.epoch;

    CHECK(burin_linux_set_surface_image_atlas(99U, NULL) == BURIN_LINUX_ERR_INVALID_ARG);
    CHECK(slot->image_atlas.epoch == epoch);

    /* The stubbed C API reports no texels for any handle, so every non-NULL atlas is rejected. */
    const BurinImageAtlasHandle *bogus = (const BurinImageAtlasHandle *)(uintptr_t)0x4000U;
    slot->needs_redraw = 0;
    CHECK(burin_linux_set_surface_image_atlas(7U, bogus) == BURIN_LINUX_ERR_INVALID_ARG);
    CHECK(slot->image_atlas.atlas == NULL);
    CHECK(slot->image_atlas.epoch == epoch);
    CHECK(slot->needs_redraw == 0);

    CHECK(burin_linux_set_surface_image_atlas(7U, NULL) == BURIN_LINUX_OK);
    CHECK(slot->image_atlas.epoch == epoch + 1U);
    CHECK(slot->needs_redraw == 1);
    CHECK(burin_desktop_image_stale(&slot->image_atlas));

    CHECK(burin_linux_destroy_surface_window(7U) == BURIN_LINUX_OK);
    CHECK(find_surface(7U) == NULL);
}

static int g_backdrop_calls = 0;
static int g_backdrop_low_power = -1;
static int g_backdrop_solid = -1;

static void record_backdrop(void *user, uint32_t surface_id, int focused, int low_power, int solid) {
    (void)user;
    (void)focused;
    CHECK(surface_id == 7U);
    ++g_backdrop_calls;
    g_backdrop_low_power = low_power;
    g_backdrop_solid = solid;
}

static void test_low_power_mode_updates_open_surfaces(void) {
    memset(&g_wl, 0, sizeof(g_wl));
    g_callbacks.on_backdrop_state = record_backdrop;
    BurinDesktopSurfaceConfig cfg;
    memset(&cfg, 0, sizeof(cfg));
    cfg.width = 16U;
    cfg.height = 8U;
    cfg.backdrop_material = BURIN_MATERIAL_LINUX_XDG_BLUR;

    CHECK(burin_linux_is_low_power_mode_active() == 0);
    CHECK(burin_linux_create_surface_window(7U, &cfg) == BURIN_LINUX_OK);
    LinuxSurfaceSlot *slot = find_surface(7U);
    CHECK(slot != NULL);
    CHECK(g_backdrop_calls == 1 && g_backdrop_low_power == 0 && g_backdrop_solid == 0);

    slot->needs_redraw = 0;
    burin_linux_set_low_power_mode(2);
    CHECK(burin_linux_is_low_power_mode_active() == 1);
    CHECK(slot->using_solid_fallback == 1 && slot->needs_redraw == 1);
    CHECK(g_backdrop_calls == 2 && g_backdrop_low_power == 1 && g_backdrop_solid == 1);

    /* Repeating the current state changes nothing. */
    slot->needs_redraw = 0;
    burin_linux_set_low_power_mode(1);
    CHECK(g_backdrop_calls == 2 && slot->needs_redraw == 0);

    burin_linux_set_low_power_mode(0);
    CHECK(burin_linux_is_low_power_mode_active() == 0);
    CHECK(slot->using_solid_fallback == 0 && slot->needs_redraw == 1);
    CHECK(g_backdrop_calls == 3 && g_backdrop_low_power == 0 && g_backdrop_solid == 0);

    CHECK(burin_linux_destroy_surface_window(7U) == BURIN_LINUX_OK);
    memset(&g_callbacks, 0, sizeof(g_callbacks));
}

int main(void) {
    test_clipboard_nonblocking_fast_and_utf8_cap();
    test_clipboard_overall_deadline_and_cancel();
    test_shm_allocation_hardening_and_recovery();
    test_buffers_alternate_and_wait_for_release();
    test_resize_keeps_busy_buffers_until_release();
    test_frame_callback_coalesces_presents();
    test_pointer_motion_presents_only_changes();
    test_on_frame_starts_from_last_presented_pixels();
    test_image_atlas_setter_rejects_without_side_effects();
    test_low_power_mode_updates_open_surfaces();
    printf("burin-linux-wayland-test: PASS (nonblocking clipboard + hardened shm allocation + double buffering + frame pacing + image atlas binding + low-power mode)\n");
    return 0;
}
