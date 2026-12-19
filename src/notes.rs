pub(crate) const TRUSTED_OFFSET_NANOSECONDS: u64 = 500_000_000;
pub(crate) const SENTENCE_REACH_NANOSECONDS: u64 = 3_000_000_000;

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Shot {
    pub captured: u64,
    pub kept: bool,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Spoken {
    pub start: u64,
    pub timed: bool,
    pub opens: bool,
}

#[derive(Debug, PartialEq)]
pub(crate) struct Plan {
    pub unit_lines: Vec<usize>,
    pub line_labels: Vec<usize>,
}

#[derive(Clone, Copy, PartialEq)]
enum Line {
    Group(Option<usize>),
    Untimed(usize),
}

pub(crate) fn take_is_timed(has_word_times: bool, observed_offset: Option<u64>) -> bool {
    has_word_times && observed_offset.is_some_and(|offset| offset <= TRUSTED_OFFSET_NANOSECONDS)
}

fn sentence_start(captured: u64, spoken: &[Spoken]) -> u64 {
    let words = || spoken.iter().filter(|word| word.timed);
    let under_way = words()
        .find(|word| word.start > captured)
        .is_some_and(|next| !next.opens);
    if !under_way {
        return captured;
    }
    words()
        .rev()
        .find(|word| word.opens && word.start <= captured)
        .map(|opening| opening.start)
        .filter(|start| captured - start <= SENTENCE_REACH_NANOSECONDS)
        .unwrap_or(captured)
}

fn first_words(kept: &[u64], spoken: &[Spoken]) -> Vec<u64> {
    let mut starts: Vec<u64> = Vec::with_capacity(kept.len());
    for &captured in kept {
        let start = sentence_start(captured, spoken);
        let taken = starts.last().is_some_and(|previous| start <= *previous);
        starts.push(if taken { captured } else { start });
    }
    starts
}

pub(crate) fn plan(shots: &[Shot], spoken: &[Spoken]) -> Plan {
    let mut kept: Vec<u64> = shots
        .iter()
        .filter(|shot| shot.kept)
        .map(|shot| shot.captured)
        .collect();
    kept.sort_unstable();
    let starts = first_words(&kept, spoken);
    let mut lines: Vec<Line> = Vec::new();
    let mut unit_lines = Vec::with_capacity(spoken.len());
    for (unit, spoken) in spoken.iter().enumerate() {
        let line = if kept.len() < 2 {
            Line::Group(None)
        } else if spoken.timed {
            let begun = starts.partition_point(|start| *start <= spoken.start);
            Line::Group(Some(begun.saturating_sub(1)))
        } else {
            Line::Untimed(unit)
        };
        let index = lines
            .iter()
            .position(|known| *known == line)
            .unwrap_or_else(|| {
                lines.push(line);
                lines.len() - 1
            });
        unit_lines.push(index);
    }
    let line_labels = lines
        .into_iter()
        .map(|line| match line {
            Line::Group(Some(image)) => image + 1,
            Line::Group(None) | Line::Untimed(_) => 0,
        })
        .collect();
    Plan {
        unit_lines,
        line_labels,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn shot(captured: u64) -> Shot {
        Shot {
            captured,
            kept: true,
        }
    }

    fn removed(captured: u64) -> Shot {
        Shot {
            captured,
            kept: false,
        }
    }

    fn word(start: u64) -> Spoken {
        Spoken {
            start,
            timed: true,
            opens: true,
        }
    }

    fn running(start: u64) -> Spoken {
        Spoken {
            opens: false,
            ..word(start)
        }
    }

    fn untimed(start: u64) -> Spoken {
        Spoken {
            start,
            timed: false,
            opens: true,
        }
    }

    fn lines(plan: &Plan) -> Vec<(usize, Vec<usize>)> {
        plan.line_labels
            .iter()
            .enumerate()
            .map(|(line, label)| {
                let units = plan
                    .unit_lines
                    .iter()
                    .enumerate()
                    .filter(|(_, owner)| **owner == line)
                    .map(|(unit, _)| unit)
                    .collect();
                (*label, units)
            })
            .collect()
    }

    #[test]
    fn each_word_belongs_to_the_latest_screenshot_captured_at_or_before_its_start() {
        let shots = [shot(100), shot(200), shot(300)];
        let spoken = [word(100), word(150), word(199), word(200), word(350)];
        assert_eq!(
            lines(&plan(&shots, &spoken)),
            vec![(1, vec![0, 1, 2]), (2, vec![3]), (3, vec![4])],
            "a word starting exactly at a capture belongs to that capture, and a screenshot with no words gets no line"
        );
    }

    #[test]
    fn words_before_the_first_screenshot_belong_to_it() {
        let shots = [shot(100), shot(200)];
        let spoken = [word(10), word(99), word(120), word(250)];
        assert_eq!(
            lines(&plan(&shots, &spoken)),
            vec![(1, vec![0, 1, 2]), (2, vec![3])]
        );
    }

    #[test]
    fn a_screenshot_taken_mid_sentence_takes_the_sentence_from_its_start() {
        let shots = [shot(100), shot(250)];
        let spoken = [word(110), word(200), running(240), running(260), word(300)];
        assert_eq!(
            lines(&plan(&shots, &spoken)),
            vec![(1, vec![0]), (2, vec![1, 2, 3, 4])]
        );
    }

    #[test]
    fn two_screenshots_in_one_sentence_split_it_where_the_second_was_taken() {
        let shots = [shot(100), shot(250)];
        let spoken = [word(50), running(150), running(260)];
        assert_eq!(
            lines(&plan(&shots, &spoken)),
            vec![(1, vec![0, 1]), (2, vec![2])]
        );
    }

    #[test]
    fn a_sentence_running_longer_than_three_seconds_splits_where_the_screenshot_was_taken() {
        let second = 1_000_000_000;
        let shots = [shot(second), shot(6 * second)];
        for (opened, expected) in [
            (2, vec![(1, vec![0, 1]), (2, vec![2])]),
            (3, vec![(2, vec![0, 1, 2])]),
        ] {
            let spoken = [
                word(opened * second),
                running(5 * second),
                running(7 * second),
            ];
            assert_eq!(
                lines(&plan(&shots, &spoken)),
                expected,
                "a run-on transcript without punctuation must not pull minutes of speech to the next screenshot"
            );
        }
    }

    #[test]
    fn words_of_a_removed_screenshot_move_to_the_previous_remaining_one() {
        let shots = [shot(100), removed(200), shot(300)];
        let spoken = [word(110), word(210), word(310)];
        assert_eq!(
            lines(&plan(&shots, &spoken)),
            vec![(1, vec![0, 1]), (2, vec![2])],
            "the removed screenshot's word joins screenshot 1 and the third capture is image 2"
        );
    }

    #[test]
    fn words_of_a_removed_first_screenshot_join_the_next_one() {
        let shots = [removed(100), shot(200), shot(300)];
        let spoken = [word(50), word(150), word(250), word(350)];
        assert_eq!(
            lines(&plan(&shots, &spoken)),
            vec![(1, vec![0, 1, 2]), (2, vec![3])]
        );
    }

    #[test]
    fn fewer_than_two_images_put_every_word_on_one_unlabelled_line() {
        let spoken = [word(50), untimed(0), word(250)];
        for shots in [vec![], vec![shot(100)], vec![shot(100), removed(200)]] {
            assert_eq!(lines(&plan(&shots, &spoken)), vec![(0, vec![0, 1, 2])]);
        }
    }

    #[test]
    fn an_untimed_take_is_its_own_unlabelled_line_in_spoken_order() {
        let shots = [shot(100), shot(200)];
        let spoken = [word(150), untimed(0), untimed(0), word(250)];
        assert_eq!(
            lines(&plan(&shots, &spoken)),
            vec![(1, vec![0]), (0, vec![1]), (0, vec![2]), (2, vec![3])]
        );
    }

    #[test]
    fn nothing_spoken_plans_no_lines() {
        assert_eq!(
            plan(&[shot(1), shot(2)], &[]),
            Plan {
                unit_lines: vec![],
                line_labels: vec![]
            }
        );
    }

    #[test]
    fn a_transcript_without_word_times_is_untimed() {
        assert!(!take_is_timed(false, Some(0)));
        assert!(!take_is_timed(false, None));
    }

    #[test]
    fn missing_capture_timing_is_untimed() {
        assert!(!take_is_timed(true, None));
    }

    #[test]
    fn offset_limit_is_500_ms_because_a_spoken_word_lasts_200_to_500_ms() {
        assert_eq!(
            TRUSTED_OFFSET_NANOSECONDS, 500_000_000,
            "a spoken word lasts roughly 200 to 500 ms, so a larger clock error can move a word across a screenshot boundary"
        );
        assert!(take_is_timed(true, Some(0)));
        assert!(take_is_timed(true, Some(500_000_000)));
        assert!(
            !take_is_timed(true, Some(500_000_001)),
            "an observed offset above 500 ms can move a word across a screenshot boundary, so the take is untimed"
        );
    }
}
