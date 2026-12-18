mod notes;

use std::collections::HashSet;
use std::rc::Rc;

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Point {
    x: f64,
    y: f64,
}

impl Point {
    fn distance(self, other: Self) -> f64 {
        (self.x - other.x).hypot(self.y - other.y)
    }

    fn distance_to_segment(self, start: Self, end: Self) -> f64 {
        let dx = end.x - start.x;
        let dy = end.y - start.y;
        let length_squared = dx * dx + dy * dy;
        if length_squared == 0.0 {
            return self.distance(start);
        }
        let fraction =
            (((self.x - start.x) * dx + (self.y - start.y) * dy) / length_squared).clamp(0.0, 1.0);
        self.distance(Self {
            x: start.x + fraction * dx,
            y: start.y + fraction * dy,
        })
    }

    fn valid(self) -> bool {
        self.x.is_finite() && self.y.is_finite() && self.x >= 0.0 && self.y >= 0.0
    }
}

const PIN_DIGIT_WIDTH: f64 = 8.5;
const TRAIL_STEP: f64 = 4.0;

fn sample_trail(trail: &[Point]) -> Vec<Point> {
    let valid: Vec<Point> = trail
        .iter()
        .copied()
        .filter(|point| point.valid())
        .collect();
    let mut samples: Vec<Point> = valid.first().copied().into_iter().collect();
    for pair in valid.windows(2) {
        let steps = (pair[0].distance(pair[1]) / TRAIL_STEP).ceil().max(1.0) as usize;
        samples.extend((1..=steps).map(|step| {
            let fraction = step as f64 / steps as f64;
            Point {
                x: pair[0].x + (pair[1].x - pair[0].x) * fraction,
                y: pair[0].y + (pair[1].y - pair[0].y) * fraction,
            }
        }));
    }
    samples
}

#[derive(Clone, Copy, PartialEq)]
#[repr(usize)]
enum Kind {
    Pen = 0,
    Arrow,
    Rectangle,
    Pin,
}

struct Mark {
    scene: u64,
    kind: Kind,
    points: Box<[Point]>,
    pin: usize,
}

impl Mark {
    fn hit(&self, point: Point) -> bool {
        let start = self.points[0];
        let end = self.points[self.points.len() - 1];
        match self.kind {
            Kind::Pen => {
                self.points.len() == 1 && point.distance(start) <= 10.0
                    || self
                        .points
                        .windows(2)
                        .any(|pair| point.distance_to_segment(pair[0], pair[1]) <= 10.0)
            }
            Kind::Arrow => point.distance_to_segment(start, end) <= 10.0,
            Kind::Rectangle => {
                let corners = [
                    start,
                    Point {
                        x: end.x,
                        y: start.y,
                    },
                    end,
                    Point {
                        x: start.x,
                        y: end.y,
                    },
                    start,
                ];
                corners
                    .windows(2)
                    .any(|edge| point.distance_to_segment(edge[0], edge[1]) <= 10.0)
            }
            Kind::Pin => {
                let digits = self.pin.max(1).to_string().len() as f64;
                let reach = (PIN_DIGIT_WIDTH * digits + 7.0) / 2.0 - 12.0;
                let reach = reach.max(0.0);
                point.distance_to_segment(
                    Point {
                        x: start.x - reach,
                        y: start.y,
                    },
                    Point {
                        x: start.x + reach,
                        y: start.y,
                    },
                ) <= 15.0
            }
        }
    }
}

type Marks = Vec<Rc<Mark>>;

#[derive(Default)]
pub struct History {
    current: Marks,
    past: Vec<Marks>,
    future: Vec<Marks>,
}

impl History {
    fn replace(&mut self, next: Marks) {
        self.past.push(std::mem::replace(&mut self.current, next));
        self.future.clear();
    }

    fn add(&mut self, scene: u64, kind: usize, points: &[Point]) -> bool {
        let kind = match kind {
            0 => Kind::Pen,
            1 => Kind::Arrow,
            2 => Kind::Rectangle,
            3 => Kind::Pin,
            _ => return false,
        };
        if scene == 0 || points.is_empty() || !points.iter().all(|point| point.valid()) {
            return false;
        }
        let pin = if kind == Kind::Pin {
            1 + self.current.iter().map(|mark| mark.pin).max().unwrap_or(0)
        } else {
            0
        };
        let mut next = self.current.clone();
        next.push(Rc::new(Mark {
            scene,
            kind,
            points: points.into(),
            pin,
        }));
        self.replace(next);
        true
    }

    fn trail_hits(&self, scene: u64, trail: &[Point]) -> Vec<usize> {
        let samples = sample_trail(trail);
        self.current
            .iter()
            .enumerate()
            .filter(|(_, mark)| mark.scene == scene && samples.iter().any(|point| mark.hit(*point)))
            .map(|(index, _)| index)
            .collect()
    }

    fn erase_trail(&mut self, scene: u64, trail: &[Point]) -> bool {
        let hits = self.trail_hits(scene, trail);
        if hits.is_empty() {
            return false;
        }
        let next = self
            .current
            .iter()
            .enumerate()
            .filter(|(index, _)| !hits.contains(index))
            .map(|(_, mark)| Rc::clone(mark))
            .collect();
        self.replace(next);
        true
    }

    fn remove_scene(&mut self, scene: u64) -> bool {
        let remaining: Marks = self
            .current
            .iter()
            .filter(|mark| mark.scene != scene)
            .cloned()
            .collect();
        if remaining.len() == self.current.len() {
            return false;
        }
        self.replace(remaining);
        true
    }

    fn undo(&mut self) -> bool {
        let Some(previous) = self.past.pop() else {
            return false;
        };
        self.future
            .push(std::mem::replace(&mut self.current, previous));
        true
    }

    fn redo(&mut self) -> bool {
        let Some(next) = self.future.pop() else {
            return false;
        };
        self.past.push(std::mem::replace(&mut self.current, next));
        true
    }

    fn retains_scene(&self, scene: u64) -> bool {
        std::iter::once(&self.current)
            .chain(&self.past)
            .chain(&self.future)
            .any(|marks| marks.iter().any(|mark| mark.scene == scene))
    }

    fn scenes(&self) -> impl Iterator<Item = u64> {
        let mut visited = HashSet::new();
        self.current
            .iter()
            .map(|mark| mark.scene)
            .filter(move |scene| visited.insert(*scene))
    }
}

#[repr(C)]
#[derive(Default)]
pub struct MarkInfo {
    scene: u64,
    kind: usize,
    point_count: usize,
    pin: usize,
}

#[unsafe(no_mangle)]
extern "C" fn annotate_new() -> *mut History {
    Box::into_raw(Box::new(History::default()))
}

#[unsafe(no_mangle)]
unsafe extern "C" fn annotate_free(history: *mut History) {
    if !history.is_null() {
        drop(unsafe { Box::from_raw(history) });
    }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn annotate_add(
    history: Option<&mut History>,
    scene: u64,
    kind: usize,
    points: *const Point,
    count: usize,
) -> bool {
    let Some(history) = history else { return false };
    if points.is_null() || count == 0 || count > isize::MAX as usize / size_of::<Point>() {
        return false;
    }
    history.add(scene, kind, unsafe {
        std::slice::from_raw_parts(points, count)
    })
}

unsafe fn trail<'a>(points: *const Point, count: usize) -> Option<&'a [Point]> {
    if points.is_null() || count == 0 || count > isize::MAX as usize / size_of::<Point>() {
        return None;
    }
    Some(unsafe { std::slice::from_raw_parts(points, count) })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn annotate_trail_hits(
    history: Option<&History>,
    scene: u64,
    points: *const Point,
    count: usize,
    indices: *mut usize,
    capacity: usize,
) -> usize {
    let (Some(history), Some(points)) = (history, unsafe { trail(points, count) }) else {
        return 0;
    };
    if indices.is_null() || capacity == 0 || capacity > isize::MAX as usize / size_of::<usize>() {
        return 0;
    }
    let output = unsafe { std::slice::from_raw_parts_mut(indices, capacity) };
    let hits = history.trail_hits(scene, points);
    for (slot, index) in output.iter_mut().zip(&hits) {
        *slot = *index;
    }
    hits.len().min(capacity)
}

#[unsafe(no_mangle)]
unsafe extern "C" fn annotate_erase_trail(
    history: Option<&mut History>,
    scene: u64,
    points: *const Point,
    count: usize,
) -> bool {
    let (Some(history), Some(points)) = (history, unsafe { trail(points, count) }) else {
        return false;
    };
    history.erase_trail(scene, points)
}

#[unsafe(no_mangle)]
extern "C" fn annotate_remove_scene(history: Option<&mut History>, scene: u64) -> bool {
    history.is_some_and(|history| history.remove_scene(scene))
}

#[unsafe(no_mangle)]
extern "C" fn annotate_undo(history: Option<&mut History>) -> bool {
    history.is_some_and(History::undo)
}

#[unsafe(no_mangle)]
extern "C" fn annotate_redo(history: Option<&mut History>) -> bool {
    history.is_some_and(History::redo)
}

#[unsafe(no_mangle)]
extern "C" fn annotate_can_undo(history: Option<&History>) -> bool {
    history.is_some_and(|history| !history.past.is_empty())
}

#[unsafe(no_mangle)]
extern "C" fn annotate_can_redo(history: Option<&History>) -> bool {
    history.is_some_and(|history| !history.future.is_empty())
}

#[unsafe(no_mangle)]
extern "C" fn annotate_count(history: Option<&History>) -> usize {
    history.map_or(0, |history| history.current.len())
}

#[unsafe(no_mangle)]
extern "C" fn annotate_mark(history: Option<&History>, index: usize) -> MarkInfo {
    history
        .and_then(|history| history.current.get(index))
        .map_or_else(MarkInfo::default, |mark| MarkInfo {
            scene: mark.scene,
            kind: mark.kind as usize,
            point_count: mark.points.len(),
            pin: mark.pin,
        })
}

#[unsafe(no_mangle)]
extern "C" fn annotate_point(history: Option<&History>, index: usize, point: usize) -> Point {
    history
        .and_then(|history| history.current.get(index))
        .and_then(|mark| mark.points.get(point))
        .copied()
        .unwrap_or_default()
}

#[unsafe(no_mangle)]
unsafe extern "C" fn annotate_scenes(
    history: Option<&History>,
    output: *mut u64,
    capacity: usize,
) -> usize {
    let Some(history) = history else { return 0 };
    if output.is_null() || capacity == 0 || capacity > isize::MAX as usize / size_of::<u64>() {
        return 0;
    }
    let output = unsafe { std::slice::from_raw_parts_mut(output, capacity) };
    let mut written = 0;
    for (slot, id) in output.iter_mut().zip(history.scenes()) {
        *slot = id;
        written += 1;
    }
    written
}

#[unsafe(no_mangle)]
extern "C" fn annotate_retains_scene(history: Option<&History>, scene: u64) -> bool {
    history.is_some_and(|history| history.retains_scene(scene))
}

#[unsafe(no_mangle)]
extern "C" fn annotate_take_is_timed(
    has_word_times: bool,
    has_offset: bool,
    observed_offset: u64,
) -> bool {
    notes::take_is_timed(has_word_times, has_offset.then_some(observed_offset))
}

#[unsafe(no_mangle)]
unsafe extern "C" fn annotate_plan_notes(
    shots: *const notes::Shot,
    shot_count: usize,
    spoken: *const notes::Spoken,
    spoken_count: usize,
    unit_lines: *mut usize,
    line_labels: *mut usize,
) -> usize {
    if spoken_count == 0
        || spoken.is_null()
        || unit_lines.is_null()
        || line_labels.is_null()
        || (shot_count > 0 && shots.is_null())
        || shot_count > isize::MAX as usize / size_of::<notes::Shot>()
        || spoken_count > isize::MAX as usize / size_of::<notes::Spoken>()
    {
        return 0;
    }
    let shots = if shot_count == 0 {
        &[][..]
    } else {
        unsafe { std::slice::from_raw_parts(shots, shot_count) }
    };
    let spoken = unsafe { std::slice::from_raw_parts(spoken, spoken_count) };
    let plan = notes::plan(shots, spoken);
    unsafe { std::slice::from_raw_parts_mut(unit_lines, spoken_count) }
        .copy_from_slice(&plan.unit_lines);
    let labels = unsafe { std::slice::from_raw_parts_mut(line_labels, spoken_count) };
    labels[..plan.line_labels.len()].copy_from_slice(&plan.line_labels);
    plan.line_labels.len()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn point(x: f64, y: f64) -> Point {
        Point { x, y }
    }

    #[test]
    fn erasing_final_mark_in_a_scene_preserves_other_scenes_and_is_undoable() {
        let mut history = History::default();
        for scene in [1, 2, 3] {
            assert!(history.add(scene, 0, &[point(0.0, 0.0), point(80.0, 80.0)]));
        }

        assert!(history.erase_trail(2, &[point(40.0, 40.0)]));
        assert_eq!(history.scenes().collect::<Vec<_>>(), [1, 3]);
        assert!(history.undo());
        assert_eq!(history.current[1].scene, 2);
        assert!(history.redo());
        assert_eq!(history.current[1].scene, 3);
    }

    #[test]
    fn clearing_a_screen_is_undoable_and_branching_drops_unreachable_redo_scenes() {
        let mut history = History::default();
        assert!(history.add(1, 3, &[point(30.0, 30.0)]));
        assert!(history.add(2, 3, &[point(35.0, 35.0)]));
        assert!(history.add(2, 0, &[point(5.0, 5.0)]));
        assert!(history.remove_scene(2));
        assert_eq!(history.scenes().collect::<Vec<_>>(), [1]);
        assert!(history.undo());
        assert_eq!(history.current.len(), 3);
        assert!(history.undo());
        assert!(history.undo());
        assert!(history.retains_scene(2));
        assert!(history.add(3, 3, &[point(30.0, 30.0)]));
        assert!(!history.redo());
        assert!(!history.retains_scene(2));
        assert_eq!(history.current[1].pin, 2);
    }

    #[test]
    fn eraser_hits_rectangle_edge_instead_of_its_interior() {
        let mut history = History::default();
        assert!(history.add(1, 2, &[point(10.0, 10.0), point(70.0, 70.0)]));
        assert!(!history.erase_trail(1, &[point(40.0, 40.0)]));
        assert!(history.erase_trail(1, &[point(70.0, 40.0)]));
    }

    #[test]
    fn eraser_reaches_the_ends_of_a_widened_pin_badge() {
        let mut history = History::default();
        for _ in 0..99 {
            assert!(history.add(1, 3, &[point(500.0, 500.0)]));
        }
        assert!(history.add(1, 3, &[point(100.0, 100.0)]));
        assert_eq!(history.current[99].pin, 100);
        assert!(!history.erase_trail(1, &[point(100.0, 116.0)]));
        assert!(history.erase_trail(1, &[point(119.0, 100.0)]));
        assert!(!history.erase_trail(1, &[point(516.0, 500.0)]));
    }

    #[test]
    fn trail_erases_only_marks_its_path_touches_in_one_undoable_step() {
        let mut history = History::default();
        assert!(history.add(1, 1, &[point(10.0, 50.0), point(90.0, 50.0)]));
        assert!(history.add(1, 1, &[point(10.0, 150.0), point(90.0, 150.0)]));
        assert!(history.add(1, 3, &[point(50.0, 250.0)]));
        assert!(history.add(2, 1, &[point(10.0, 50.0), point(90.0, 50.0)]));
        let trail = [point(50.0, 20.0), point(50.0, 160.0)];
        assert_eq!(history.trail_hits(1, &trail), [0, 1]);
        assert!(history.erase_trail(1, &trail));
        assert_eq!(history.current.len(), 2);
        assert_eq!(history.current[0].kind as usize, 3);
        assert_eq!(history.current[1].scene, 2);
        assert!(!history.erase_trail(1, &[point(300.0, 300.0)]));
        assert!(history.undo());
        assert_eq!(history.current.len(), 4);
    }

    #[test]
    fn a_fast_trail_still_hits_a_mark_between_its_samples() {
        let mut history = History::default();
        assert!(history.add(1, 1, &[point(100.0, 0.0), point(100.0, 200.0)]));
        assert_eq!(
            history.trail_hits(1, &[point(0.0, 100.0), point(400.0, 100.0)]),
            [0]
        );
    }
}
