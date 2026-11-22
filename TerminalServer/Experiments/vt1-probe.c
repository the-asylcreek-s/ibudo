// Standalone consumer of the public v1 API, not linked into the server.
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <ghostty/vt.h>

#define OK(call) do { GhosttyResult r = (call); if (r != GHOSTTY_SUCCESS) { \
    fprintf(stderr, "%s:%d: %s returned %d\n", __FILE__, __LINE__, #call, r); return 1; } } while (0)

static void feed(GhosttyTerminal t, const char *text) {
    ghostty_terminal_vt_write(t, (const uint8_t *)text, strlen(text));
}

static int same_text(GhosttyTerminal a, GhosttyTerminal b) {
    GhosttyFormatter fa, fb;
    OK(ghostty_formatter_terminal_new(NULL, &fa, a));
    OK(ghostty_formatter_terminal_new(NULL, &fb, b));
    uint8_t *pa, *pb;
    size_t na, nb;
    OK(ghostty_formatter_format_alloc(fa, NULL, &pa, &na));
    OK(ghostty_formatter_format_alloc(fb, NULL, &pb, &nb));
    assert(na == nb && (!na || memcmp(pa, pb, na) == 0));
    ghostty_free(NULL, pa, na);
    ghostty_free(NULL, pb, nb);
    ghostty_formatter_free(fa);
    ghostty_formatter_free(fb);
    uint16_t ax, ay, bx, by;
    OK(ghostty_terminal_get(a, GHOSTTY_TERMINAL_DATA_CURSOR_X, &ax));
    OK(ghostty_terminal_get(a, GHOSTTY_TERMINAL_DATA_CURSOR_Y, &ay));
    OK(ghostty_terminal_get(b, GHOSTTY_TERMINAL_DATA_CURSOR_X, &bx));
    OK(ghostty_terminal_get(b, GHOSTTY_TERMINAL_DATA_CURSOR_Y, &by));
    assert(ax == bx && ay == by);
    GhosttyString sa, sb;
    const GhosttyTerminalData strings[] = {GHOSTTY_TERMINAL_DATA_TITLE, GHOSTTY_TERMINAL_DATA_PWD};
    for (size_t i = 0; i < sizeof(strings) / sizeof(strings[0]); i++) {
        OK(ghostty_terminal_get(a, strings[i], &sa));
        OK(ghostty_terminal_get(b, strings[i], &sb));
        assert(sa.len == sb.len && (!sa.len || memcmp(sa.ptr, sb.ptr, sa.len) == 0));
    }
    return 0;
}

static int image_pixels(GhosttyTerminal t) {
    GhosttyKittyGraphics graphics;
    OK(ghostty_terminal_get(t, GHOSTTY_TERMINAL_DATA_KITTY_GRAPHICS, &graphics));
    GhosttyKittyGraphicsImage image = ghostty_kitty_graphics_image(graphics, 7);
    assert(image);
    GhosttyString pixels;
    OK(ghostty_kitty_graphics_image_get(image, GHOSTTY_KITTY_GRAPHICS_IMAGE_DATA_PIXELS, &pixels));
    assert(pixels.len == 3 && memcmp(pixels.ptr, "\xff\x00\x00", 3) == 0);
    return 0;
}

static int snapshots(const char *prefix, const char *tail) {
    GhosttyTerminal source;
    OK(ghostty_terminal_new(NULL, &source, 215, 24));
    size_t limit = 1024 * 1024;
    OK(ghostty_terminal_set(source, GHOSTTY_TERMINAL_OPT_CONTINUATION_MAX_BYTES, &limit));
    for (int i = 0; i < 1000; i++) {
        char line[80];
        snprintf(line, sizeof(line), "HISTORY_%04d\r\n", i);
        feed(source, line);
    }
    feed(source, "PRIMARY\x1b[?1049hALTERNATE");
    // Uncompressed RGB avoids a platform PNG decoder dependency.
    feed(source, "\x1b_Ga=T,f=24,s=1,v=1,i=7,q=2;/wAA\x1b\\");
    assert(image_pixels(source) == 0);
    feed(source, prefix);
    uint8_t *data;
    size_t length;
    OK(ghostty_snapshot_encode_alloc(source, NULL, &data, &length));
    GhosttySnapshotDecoder decoder;
    OK(ghostty_snapshot_decoder_new_buf(NULL, &decoder, data, length));
    bool compress = true;
    OK(ghostty_snapshot_decoder_set(decoder, GHOSTTY_SNAPSHOT_DECODER_OPT_COMPRESS_HISTORY, &compress));
    GhosttyTerminal restored;
    OK(ghostty_snapshot_decoder_ready(decoder, &restored));
    // New output is legal before old history/image pixels finish arriving.
    feed(source, tail);
    feed(restored, tail);
    assert(same_text(source, restored) == 0);
    size_t records = 0;
    GhosttyResult result;
    while ((result = ghostty_snapshot_decoder_next(decoder)) == GHOSTTY_SUCCESS) records++;
    assert(result == GHOSTTY_NO_VALUE && records > 0);
    assert(image_pixels(restored) == 0);
    assert(same_text(source, restored) == 0);
    feed(source, "\x1b[?1049l_PRIMARY_TAIL");
    feed(restored, "\x1b[?1049l_PRIMARY_TAIL");
    assert(same_text(source, restored) == 0);
    printf("snapshot: %zu bytes, %zu deferred records; screens/history/continuation/image passed\n", length, records);
    ghostty_snapshot_decoder_free(decoder);
    ghostty_terminal_free(restored);
    ghostty_free(NULL, data, length);
    ghostty_terminal_free(source);
    return 0;
}

typedef struct { uint8_t data[256]; size_t len; } Capture;
static void capture(GhosttyTerminal terminal, void *userdata, const uint8_t *data, size_t len) {
    (void)terminal;
    Capture *out = userdata;
    assert(out->len + len <= sizeof(out->data));
    memcpy(out->data + out->len, data, len);
    out->len += len;
}
static bool paste_read(void *userdata, GhosttyString mime, GhosttyWriter writer) {
    (void)mime;
    const char *text = userdata;
    return writer.write(writer.userdata, (const uint8_t *)text, strlen(text));
}

static int input(void) {
    GhosttyTerminal t;
    OK(ghostty_terminal_new(NULL, &t, 80, 24));
    GhosttyKeyEncoder keys;
    GhosttyKeyEvent key;
    OK(ghostty_key_encoder_new(NULL, &keys));
    OK(ghostty_key_event_new(NULL, &key));
    OK(ghostty_key_event_set_action(key, GHOSTTY_KEY_ACTION_PRESS));
    OK(ghostty_key_event_set_key(key, GHOSTTY_KEY_ARROW_UP));
    uint8_t bytes[128];
    size_t len;
    OK(ghostty_key_encoder_set_from_terminal(keys, t));
    OK(ghostty_key_encoder_encode(keys, key, bytes, sizeof(bytes), &len));
    assert(len == 3 && memcmp(bytes, "\x1b[A", len) == 0);
    feed(t, "\x1b[?1h");
    OK(ghostty_key_encoder_set_from_terminal(keys, t));
    OK(ghostty_key_encoder_encode(keys, key, bytes, sizeof(bytes), &len));
    assert(len == 3 && memcmp(bytes, "\x1bOA", len) == 0);
    feed(t, "\x1b[>1u");
    OK(ghostty_key_event_set_key(key, GHOSTTY_KEY_C));
    OK(ghostty_key_event_set_mods(key, GHOSTTY_MODS_CTRL));
    OK(ghostty_key_event_set_unshifted_codepoint(key, 'c'));
    OK(ghostty_key_encoder_set_from_terminal(keys, t));
    OK(ghostty_key_encoder_encode(keys, key, bytes, sizeof(bytes), &len));
    assert(len == 7 && memcmp(bytes, "\x1b[99;5u", len) == 0);
    ghostty_key_event_free(key);
    ghostty_key_encoder_free(keys);

    GhosttyMouseEncoder mouse;
    GhosttyMouseEvent click;
    OK(ghostty_mouse_encoder_new(NULL, &mouse));
    OK(ghostty_mouse_event_new(NULL, &click));
    GhosttyMouseEncoderSize size = {.size = sizeof(size), .screen_width = 800,
        .screen_height = 480, .cell_width = 10, .cell_height = 20};
    OK(ghostty_mouse_encoder_set(mouse, GHOSTTY_MOUSE_ENCODER_OPT_SIZE, &size));
    OK(ghostty_mouse_event_set_action(click, GHOSTTY_MOUSE_ACTION_PRESS));
    OK(ghostty_mouse_event_set_button(click, GHOSTTY_MOUSE_BUTTON_LEFT));
    OK(ghostty_mouse_event_set_position(click, (GhosttyMousePosition){.x = 50, .y = 40}));
    OK(ghostty_mouse_encoder_set_from_terminal(mouse, t));
    OK(ghostty_mouse_encoder_encode(mouse, click, bytes, sizeof(bytes), &len));
    assert(len == 0);
    feed(t, "\x1b[?1000h\x1b[?1006h");
    OK(ghostty_mouse_encoder_set_from_terminal(mouse, t));
    OK(ghostty_mouse_encoder_encode(mouse, click, bytes, sizeof(bytes), &len));
    assert(len == 9 && memcmp(bytes, "\x1b[<0;6;3M", len) == 0);
    ghostty_mouse_event_free(click);
    ghostty_mouse_encoder_free(mouse);

    Capture out = {0};
    OK(ghostty_terminal_set(t, GHOSTTY_TERMINAL_OPT_USERDATA, &out));
    OK(ghostty_terminal_set(t, GHOSTTY_TERMINAL_OPT_WRITE_PTY, capture));
    GhosttyString mime = {.ptr = (const uint8_t *)"text/plain", .len = 10};
    GhosttyPaste paste = {.size = sizeof(paste), .location = GHOSTTY_CLIPBOARD_LOCATION_STANDARD,
        .source = GHOSTTY_PASTE_SOURCE_CLIPBOARD, .mimes = &mime, .mimes_len = 1,
        .reader = {.read = paste_read, .userdata = "hello"}};
    bool pasted;
    OK(ghostty_terminal_paste(t, &paste, &pasted));
    assert(pasted && out.len == 5 && memcmp(out.data, "hello", 5) == 0);
    feed(t, "\x1b[?2004h");
    out.len = 0;
    OK(ghostty_terminal_paste(t, &paste, &pasted));
    const char *expected = "\x1b[200~hello\x1b[201~";
    assert(pasted && out.len == strlen(expected) && memcmp(out.data, expected, out.len) == 0);
    ghostty_terminal_free(t);
    puts("input: cursor/Kitty keys, mouse modes, plain/bracketed paste passed");
    return 0;
}

int main(void) {
    assert(GHOSTTY_VT_VERSION_MAJOR == 1);
    printf("libghostty-vt headers %s, runtime %s\n", GHOSTTY_VT_VERSION, ghostty_version());
    if (snapshots("\x1b[38;2;12", ";34;56mCOLOR") ||
        snapshots("\xf0\x9f", "\x99\x82UTF8") ||
        snapshots("\x1b]2;partial", " title\x1b\\TITLE") || input()) return 1;
    return 0;
}
