import { describe, expect, it, vi } from "vitest";

const rpc = vi.fn();
vi.mock("@/lib/supabase", () => ({ supabase: { rpc: (...a: unknown[]) => rpc(...a) } }));

import {
  courtLinkUrl,
  createCourtLink,
  displayLiveScore,
  parseLiveScore,
  releaseMatchToBoard,
} from "../boardFeed";
import type { MatchRow } from "@/types/database";

const live = {
  side_a: 4,
  side_b: 2,
  serving_side: "a",
  server_number: 1,
  game_over: false,
  seq: 7,
  device_id: "dev1",
  link_id: "link1",
  updated_at: "2026-12-07T17:00:00Z",
};

const match = (over: Partial<MatchRow> = {}): MatchRow => ({
  id: "m1",
  event_id: "e1",
  stage: "group_rr",
  group_label: null,
  knockout_round: null,
  round: 1,
  court: 1,
  side_a_player_ids: ["p1"],
  side_b_player_ids: ["p2"],
  side_a_pair_id: null,
  side_b_pair_id: null,
  status: "in_progress",
  winner_side: null,
  scores: null,
  scheduled_at: null,
  completed_at: null,
  created_at: "",
  updated_at: "",
  live_score: live,
  board_locked: false,
  ...over,
});

describe("parseLiveScore", () => {
  it("reads a board score", () => {
    expect(parseLiveScore(live)).toEqual(live);
  });

  it("rejects junk", () => {
    expect(parseLiveScore(null)).toBeNull();
    expect(parseLiveScore("4-2")).toBeNull();
    expect(parseLiveScore([4, 2])).toBeNull();
    expect(parseLiveScore({ side_a: 4 })).toBeNull();
    expect(parseLiveScore({ side_a: -1, side_b: 0 })).toBeNull();
    expect(parseLiveScore({ side_a: 1.5, side_b: 0 })).toBeNull();
  });

  it("drops bad optional fields instead of failing", () => {
    const p = parseLiveScore({ side_a: 1, side_b: 0, serving_side: "left", server_number: 3 });
    expect(p).toMatchObject({ side_a: 1, side_b: 0, serving_side: null, server_number: null, game_over: false });
  });
});

describe("displayLiveScore — the organizer always wins", () => {
  it("shows the board score on a live, untouched match", () => {
    expect(displayLiveScore(match())?.side_a).toBe(4);
  });

  it("hides it once the organizer has locked the match", () => {
    expect(displayLiveScore(match({ board_locked: true }))).toBeNull();
  });

  it("hides it once the match is finished", () => {
    expect(displayLiveScore(match({ status: "completed" }))).toBeNull();
    expect(displayLiveScore(match({ status: "forfeit_a" }))).toBeNull();
  });

  it("hides it when a typed score exists", () => {
    expect(displayLiveScore(match({ scores: { side_a: 11, side_b: 3 } }))).toBeNull();
  });

  it("is null for rows from before the migration", () => {
    expect(displayLiveScore(match({ live_score: undefined, board_locked: undefined }))).toBeNull();
  });
});

describe("RPC wrappers", () => {
  it("createCourtLink calls create_court_link", async () => {
    rpc.mockResolvedValueOnce({ data: { token: "t" }, error: null });
    await expect(createCourtLink("e1", 2)).resolves.toEqual({ token: "t" });
    expect(rpc).toHaveBeenCalledWith("create_court_link", { _event_id: "e1", _court: 2 });
  });

  it("releaseMatchToBoard throws on error", async () => {
    rpc.mockResolvedValueOnce({ data: null, error: new Error("not allowed") });
    await expect(releaseMatchToBoard("m1")).rejects.toThrow("not allowed");
  });

  it("courtLinkUrl", () => {
    expect(courtLinkUrl("abc", "https://x.app")).toBe("https://x.app/court/abc");
  });
});
