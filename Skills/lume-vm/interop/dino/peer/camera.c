/* The virtual camera: a PipeWire video source, 640x480 I420 at 30 fps. One colour, with a white square that runs to
 * the right along the middle, so that a frozen picture shows, and a dark one in the top left corner, so that a turned or
 * mirrored picture does. A timer drives it: GStreamer's pipewiresink in provide mode stops for good when the machine is
 * busy. Usage: camera 0xRRGGBB */
#include <spa/param/video/format-utils.h>
#include <spa/param/props.h>
#include <spa/param/buffers.h>
#include <pipewire/pipewire.h>

enum { W = 640, H = 480, SIZE = W * H * 3 / 2 };
static struct pw_main_loop *loop;
static struct pw_stream *stream;
static struct spa_source *timer;
static uint8_t luma, cb, cr;
static uint32_t frame;

static void on_process(void *data)
{
    struct pw_buffer *b = pw_stream_dequeue_buffer(stream);
    if (!b)
        return; /* the consumer holds them all; the next tick tries again */
    struct spa_data *d = &b->buffer->datas[0];
    if (!d->data || d->maxsize < SIZE) {
        pw_stream_queue_buffer(stream, b);
        return;
    }
    uint8_t *p = d->data;
    memset(p, luma, W * H);
    memset(p + W * H, cb, W * H / 4);
    memset(p + W * H * 5 / 4, cr, W * H / 4);
    uint32_t left = 160 + frame * 4 % 320 / 2 * 2;
    for (int y = 200; y < 240; y++)
        memset(p + y * W + left, 235, 40);
    for (int y = 100; y < 120; y++) {
        memset(p + W * H + y * W / 2 + left / 2, 128, 20);
        memset(p + W * H * 5 / 4 + y * W / 2 + left / 2, 128, 20);
    }
    for (int y = 0; y < 80; y++)
        memset(p + y * W, 16, 80);
    /* Without a time of its own every buffer gets the same one, and Dino shows the first picture only. */
    struct spa_meta_header *h = spa_buffer_find_meta_data(b->buffer, SPA_META_Header, sizeof(*h));
    if (h) {
        struct timespec now;
        clock_gettime(CLOCK_MONOTONIC, &now);
        h->pts = SPA_TIMESPEC_TO_NSEC(&now);
        h->dts_offset = 0;
        h->flags = 0;
        h->seq = frame;
    }
    frame++;
    d->chunk->offset = 0;
    d->chunk->stride = W;
    d->chunk->size = SIZE;
    pw_stream_queue_buffer(stream, b);
}

static void on_tick(void *data, uint64_t expirations) { pw_stream_trigger_process(stream); }

static void on_state(void *data, enum pw_stream_state old, enum pw_stream_state state, const char *error)
{
    fprintf(stderr, "%s after %u frames %s\n", pw_stream_state_as_string(state), frame, error ? error : "");
    struct timespec first = { 0, 1 }, every = { 0, SPA_NSEC_PER_SEC / 30 }, never = { 0, 0 };
    bool on = state == PW_STREAM_STATE_STREAMING;
    pw_loop_update_timer(pw_main_loop_get_loop(loop), timer, on ? &first : &never, on ? &every : &never, false);
    if (state == PW_STREAM_STATE_ERROR || state == PW_STREAM_STATE_UNCONNECTED)
        pw_main_loop_quit(loop);
}

static void on_param(void *data, uint32_t id, const struct spa_pod *param)
{
    if (!param || id != SPA_PARAM_Format)
        return;
    uint8_t space[512];
    struct spa_pod_builder b = SPA_POD_BUILDER_INIT(space, sizeof(space));
    const struct spa_pod *params[2] = { spa_pod_builder_add_object(&b, SPA_TYPE_OBJECT_ParamBuffers, SPA_PARAM_Buffers,
        SPA_PARAM_BUFFERS_buffers, SPA_POD_CHOICE_RANGE_Int(8, 2, 16), SPA_PARAM_BUFFERS_blocks, SPA_POD_Int(1),
        SPA_PARAM_BUFFERS_size, SPA_POD_Int(SIZE), SPA_PARAM_BUFFERS_stride, SPA_POD_Int(W),
        SPA_PARAM_BUFFERS_dataType, SPA_POD_CHOICE_FLAGS_Int(1 << SPA_DATA_MemFd)),
        spa_pod_builder_add_object(&b, SPA_TYPE_OBJECT_ParamMeta, SPA_PARAM_Meta, SPA_PARAM_META_type, SPA_POD_Id(SPA_META_Header),
        SPA_PARAM_META_size, SPA_POD_Int(sizeof(struct spa_meta_header))) };
    pw_stream_update_params(stream, params, 2);
}

static const struct pw_stream_events events = { PW_VERSION_STREAM_EVENTS,
    .state_changed = on_state, .param_changed = on_param, .process = on_process };

int main(int argc, char **argv)
{
    unsigned rgb = argc > 1 ? strtoul(argv[1], NULL, 0) : 0x20a040;
    int r = rgb >> 16 & 255, g = rgb >> 8 & 255, b = rgb & 255;
    luma = 16 + (66 * r + 129 * g + 25 * b) / 256;
    cb = 128 + (-38 * r - 74 * g + 112 * b) / 256;
    cr = 128 + (112 * r - 94 * g - 18 * b) / 256;
    pw_init(&argc, &argv);
    loop = pw_main_loop_new(NULL);
    timer = pw_loop_add_timer(pw_main_loop_get_loop(loop), on_tick, NULL);
    stream = pw_stream_new_simple(pw_main_loop_get_loop(loop), "camera", pw_properties_new(PW_KEY_MEDIA_CLASS, "Video/Source",
        PW_KEY_MEDIA_ROLE, "Camera", PW_KEY_NODE_NAME, "camera", PW_KEY_NODE_DESCRIPTION, "camera", NULL), &events, NULL);
    uint8_t space[512];
    struct spa_pod_builder pod = SPA_POD_BUILDER_INIT(space, sizeof(space));
    struct spa_video_info_raw info = { .format = SPA_VIDEO_FORMAT_I420, .size = SPA_RECTANGLE(W, H), .framerate = SPA_FRACTION(30, 1) };
    const struct spa_pod *params[1] = { spa_format_video_raw_build(&pod, SPA_PARAM_EnumFormat, &info) };
    if (pw_stream_connect(stream, PW_DIRECTION_OUTPUT, PW_ID_ANY, PW_STREAM_FLAG_DRIVER | PW_STREAM_FLAG_MAP_BUFFERS, params, 1) < 0)
        return 1;
    pw_main_loop_run(loop);
    return 1;
}
