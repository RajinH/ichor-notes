#include <dlfcn.h>
#include <errno.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef uint32_t (*draw_fn)(uint64_t frame);

// Used by the window thread between draw calls.
static char directory[PATH_MAX];
static unsigned long seen_generation;
static void *image;
static draw_fn draw_view;

uint32_t ichor_hot_start(const uint8_t *path, size_t length) {
    if (length == 0 || length >= sizeof(directory) || memchr(path, 0, length)) return 0;
    memcpy(directory, path, length);
    directory[length] = '\0';
    return 1;
}

static unsigned long read_generation(void) {
    char path[PATH_MAX];
    int length = snprintf(path, sizeof(path), "%s/current", directory);
    if (length < 0 || (size_t)length >= sizeof(path)) return 0;

    FILE *file = fopen(path, "r");
    if (!file) return 0;
    char text[32];
    char *line = fgets(text, sizeof(text), file);
    fclose(file);
    if (!line || text[0] < '0' || text[0] > '9') return 0;

    char *end;
    errno = 0;
    unsigned long number = strtoul(text, &end, 10);
    return errno == 0 && *end == '\n' && end[1] == '\0' ? number : 0;
}

void ichor_hot_poll(void) {
    unsigned long generation = read_generation();
    if (generation <= seen_generation) return;
    seen_generation = generation;

    // A new path for each link keeps dyld from reusing the running image.
    char path[PATH_MAX];
    int length = snprintf(path, sizeof(path), "%s/view-%lu.dylib", directory, generation);
    if (length < 0 || (size_t)length >= sizeof(path)) {
        fprintf(stderr, "Ichor Live: view library path is too long\n");
        return;
    }

    void *next = dlopen(path, RTLD_NOW | RTLD_LOCAL | RTLD_FIRST);
    if (!next) {
        fprintf(stderr, "Ichor Live: kept the previous view: %s\n", dlerror());
        return;
    }
    draw_fn entry = (draw_fn)dlsym(next, "ichor_view_draw");
    if (!entry) {
        fprintf(stderr, "Ichor Live: view library is missing ichor_view_draw\n");
        dlclose(next);
        return;
    }

    void *previous = image;
    image = next;
    draw_view = entry;
    if (previous) dlclose(previous);
    fprintf(stderr, "Ichor Live: loaded view %lu\n", generation);
}

uint32_t ichor_hot_draw(uint64_t frame) {
    return draw_view ? draw_view(frame) : 0;
}

void ichor_hot_stop(void) {
    if (image) dlclose(image);
    image = NULL;
    draw_view = NULL;
    seen_generation = 0;
    directory[0] = '\0';
}
