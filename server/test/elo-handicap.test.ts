// Elo ↔ slider (#282): the TypeScript port must reproduce the Python reference cases
// (test/data/elo-handicap-cases.json, written by ios/scripts/make_slider_calibration.py —
// the same file the Swift EloHandicapTests check) and carry the same calibration.
import { describe, expect, it } from "vitest";
import cases from "./data/elo-handicap-cases.json";
import {
  eloLogOdds,
  eloWinChance,
  gameWinChance,
  matchWinChance,
  recommendForVariant,
  recommendSliderLevel,
  SLIDER_LEVELS,
  SLIDER_LOG_ODDS,
} from "../src/elo-handicap";

const fixture = cases as {
  calibration: Record<string, number[]>;
  elo: { eloDiff: number; winChance: number; logOdds: number }[];
  match: { gameWinChance: number; gamesToWin: number; matchWinChance: number }[];
  recommend: {
    variant: string;
    eloDiff: number;
    gamesToWin: number;
    level: number;
    gameWinChanceA: number;
    adjustedGameWinChanceA: number;
  }[];
};

describe("Elo ↔ slider (#282)", () => {
  it("carries the fixture's calibration for every online variant", () => {
    expect(SLIDER_LOG_ODDS).toEqual(fixture.calibration);
    for (const id of ["plakoto", "plakoto_standard", "portes", "fevga"]) {
      const t = SLIDER_LOG_ODDS[id]!;
      expect(t).toHaveLength(SLIDER_LEVELS + 1);
      expect(t[0]).toBe(0);
      for (let l = 1; l <= SLIDER_LEVELS; l++) expect(t[l]!).toBeGreaterThanOrEqual(t[l - 1]!);
    }
  });

  it("Elo win chance and log-odds", () => {
    expect(eloWinChance(0)).toBe(0.5);
    expect(eloWinChance(400)).toBeCloseTo(10 / 11, 12);
    for (const c of fixture.elo) {
      expect(eloWinChance(c.eloDiff)).toBeCloseTo(c.winChance, 12);
      expect(eloLogOdds(c.eloDiff)).toBeCloseTo(c.logOdds, 12);
      // The log-odds of the win chance is the Elo log-odds.
      expect(Math.log(c.winChance / (1 - c.winChance))).toBeCloseTo(c.logOdds, 9);
    }
  });

  it("match ↔ game win chance", () => {
    for (const c of fixture.match) {
      expect(matchWinChance(c.gameWinChance, c.gamesToWin)).toBeCloseTo(c.matchWinChance, 12);
      expect(gameWinChance(c.matchWinChance, c.gamesToWin)).toBeCloseTo(c.gameWinChance, 9);
    }
  });

  it("recommends the Python reference level for every case", () => {
    for (const c of fixture.recommend) {
      const r = recommendForVariant(c.variant, c.eloDiff, c.gamesToWin)!;
      expect(r.level, `${c.variant} ${c.eloDiff} k=${c.gamesToWin}`).toBe(c.level);
      expect(r.gameWinChanceA).toBeCloseTo(c.gameWinChanceA, 9);
      expect(r.adjustedGameWinChanceA).toBeCloseTo(c.adjustedGameWinChanceA, 9);
    }
    expect(recommendForVariant("backgammon", 100)).toBeUndefined();
  });

  it("favours the weaker player, never overshoots by more than the nearest level", () => {
    const table = [0, 0.2, 0.4, 0.7, 1.0];
    expect(recommendSliderLevel(0, table).level).toBe(0);
    const strongA = recommendSliderLevel(120, table); // A stronger → slider favours B
    expect(strongA.level).toBeLessThan(0);
    expect(recommendSliderLevel(-120, table).level).toBe(-strongA.level);
    // A huge gap takes the top level and still leaves the stronger player ahead.
    const huge = recommendSliderLevel(1000, table);
    expect(huge.level).toBe(-SLIDER_LEVELS);
    expect(huge.adjustedGameWinChanceA).toBeGreaterThan(0.5);
    // Tie between two levels → the lower one.
    const tie = Math.log(10) / 400; // per Elo point
    const d = (0.3 / tie) * 1; // log-odds 0.3, halfway between 0.2 and 0.4
    expect(Math.abs(recommendSliderLevel(d, table).level)).toBe(1);
  });
});
