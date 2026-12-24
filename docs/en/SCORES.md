# How the scores are calculated

All scores are estimates that compare you with your own past. They are not medical measurements, and they will differ from
Zepp's, because Zepp does not publish its formulas.

Three rules hold everywhere:

1. **Missing is missing.** A score that cannot be calculated has a reason instead of a number, never 0.
2. **Your usual range comes from you.** It is the median of up to 60 earlier nights, plus or minus one spread (the median
   absolute deviation × 1.4826). It needs at least 7 values.
3. **Everything can be recalculated.** Raw readings are kept, so a change of formula applies to old days too.

The code is in [`HelioAnalytics`](../../Packages/HelioKit/Sources/HelioAnalytics): pure functions with tests. "§" points to
a section of unstrap's [calculations.md](../../third_party/unstrap/docs/algorithms/calculations.md), where most of this comes
from. "Ours" means that unstrap has no such score.

## Recovery (§5, `Recovery.swift`)

From 0 to 100%, where **80 is a usual night**. Each part gets 0 to 100 points, and the score is their weighted average.

| Part | Weight | Compared with |
|---|---|---|
| HRV (RMSSD, on a log scale) | 30 | your usual value; 40% last night, 60% the average of 7 days |
| Resting heart rate | 22 | your usual value, lower is better |
| Sleep | 16 | your sleep need |
| Sleep balance | 12 | sleep debt: up to 1 hour is free, 6 hours give 0 |
| Skin temperature | 6 | your usual value, either direction counts |
| Breathing rate | 4 | your usual value, either direction counts |
| Yesterday's load | 4 | your usual load |
| Blood oxygen | 3 | your usual value, only a drop counts |

- A part that is missing drops out, and the others share its weight.
- When HRV, resting heart rate, skin temperature or breathing scores below 40, recovery is at most that part's score plus 30.
- When several signals stay clearly off (`SignalWatch`, §6), recovery is at most 54%.
- There is no score before 7 valid nights, and it is marked as learning until 14. A valid night has at least 3 hours of sleep,
  6 HRV samples and 2 hours of heart rate.

## Sleep score (§9, `Sleep.swift`)

The strap's own score. When the strap has none: `0.7 × duration + 0.3 × continuity`.

- Duration is `100 × (sleep ÷ need)²`, at most 100.
- Continuity falls in a straight line from 100 at 30 minutes awake to 0 at 120.

Our own version does not rate sleep stages.

## Training readiness (ours, `TrainingReadiness.swift`)

`recovery − load − hard workout`, at least 0.

- **Recovery** is the score above without the part "yesterday's load", so load is not counted twice.
- **Load** is `50 × (fatigue ÷ fitness − 1.1)`, from 0 to 30. Fatigue and fitness are averages of the daily load over 7 and 42
  days (§8). Fitness counts as at least 20.
- **Hard workout** means at least 60 TRIMP in the last 3 days: `30 × (1 − hours since its end ÷ hours needed)`, where hours
  needed are `24 × TRIMP ÷ 60`, at most 48.

There is no score without recovery, or before 7 days with the strap.

## Body battery (§7, `Energy.swift`)

Minute by minute, from 0 to 100%.

- Sleep adds `0.006 × stage × calmness of heart rate × HRV × (100 − level)`.
- Effort takes `0.04 + 0.32 × TRIMP`.
- Stress above your threshold for 3 minutes takes `0.04 + 0.007 × excess`. The threshold is the median of your calm readings
  from 14 days plus 10, kept between 50 and 70.
- Being awake and calm takes `0.0005 × level`.

While your signals are in the alert state, sleep gives half and everything else costs one and a half times as much. The level
at the end of a day starts the next one.

## Load focus (ours, `LoadFocus.swift`)

What the workouts of the last 28 days were made of, by share of your heart rate reserve.

| Kind | Heart rate reserve | Short below |
|---|---|---|
| Low aerobic | under 60% | 40% of the load |
| High aerobic | 60 to 85% | 20% |
| Anaerobic | from 85% | 10% |

It needs 7 days with the strap and 3 days with a workout. It looks at heart rate only, so short sprints and lifting come out less
anaerobic than they are.

## VO₂max (`VO2Max.swift`)

The value the strap measured in the last 90 days, if there is one. Otherwise an estimate without running (Jurca 2005, §12):

`3.5 × (2.77 for men − 0.10 × age − 0.17 × BMI − 0.03 × resting heart rate + activity + 18.07)`

The estimate has a range of about ±5 and is labelled as an estimate.

## Heart rate zones (§13, `HeartRateZones.swift`)

Five zones by share of your maximum heart rate. You can enter the maximum yourself in your profile.
