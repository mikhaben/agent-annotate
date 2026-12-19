#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct AnnotateHistory AnnotateHistory;

typedef struct {
    double x;
    double y;
} AnnotatePoint;

typedef struct {
    uint64_t scene;
    size_t kind;
    size_t point_count;
    size_t pin;
} AnnotateMark;

AnnotateHistory *annotate_new(void);
void annotate_free(AnnotateHistory *history);
bool annotate_add(AnnotateHistory *history, uint64_t scene, size_t kind, const AnnotatePoint *points, size_t count);
size_t annotate_trail_hits(const AnnotateHistory *history, uint64_t scene, const AnnotatePoint *points, size_t count,
                           size_t *indices, size_t capacity);
bool annotate_erase_trail(AnnotateHistory *history, uint64_t scene, const AnnotatePoint *points, size_t count);
bool annotate_remove_scene(AnnotateHistory *history, uint64_t scene);
bool annotate_undo(AnnotateHistory *history);
bool annotate_redo(AnnotateHistory *history);
bool annotate_can_undo(const AnnotateHistory *history);
bool annotate_can_redo(const AnnotateHistory *history);
size_t annotate_count(const AnnotateHistory *history);
AnnotateMark annotate_mark(const AnnotateHistory *history, size_t index);
AnnotatePoint annotate_point(const AnnotateHistory *history, size_t mark, size_t point);
size_t annotate_scenes(const AnnotateHistory *history, uint64_t *scenes, size_t capacity);
bool annotate_retains_scene(const AnnotateHistory *history, uint64_t scene);

typedef struct {
    uint64_t captured;
    bool kept;
} AnnotateShot;

typedef struct {
    uint64_t start;
    bool timed;
    bool opens;
} AnnotateSpoken;

bool annotate_take_is_timed(bool has_word_times, bool has_offset, uint64_t observed_offset);
size_t annotate_plan_notes(const AnnotateShot *shots, size_t shot_count, const AnnotateSpoken *spoken,
                           size_t spoken_count, size_t *unit_lines, size_t *line_labels);
