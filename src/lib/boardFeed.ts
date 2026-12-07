/**
 * Round Robin side of the scoreboard feed (migration-008).
 *
 * The ScoreCaller iPhone app talks to Supabase directly with a court link
 * token (see docs/scoreboard-feed.md). This module is what the Round Robin
 * web app needs: creating court links, handing a locked match back to the
 * board, and reading the board's provisional live score off a match row.
 */
import { supabase } from "@/lib/supabase";
import type { CourtLink, LiveScore, MatchRow } from "@/types/database";

/** Create (or rotate) the link for one court. The previous link for that
 *  court stops working immediately. Organizers of the event and admins only. */
export async function createCourtLink(eventId: string, court: number): Promise<CourtLink> {
  const { data, error } = await supabase.rpc("create_court_link", {
    _event_id: eventId,
    _court: court,
  });
  if (error) throw error;
  return data as CourtLink;
}

/** Let the board post to a match again after an organizer edit locked it. */
export async function releaseMatchToBoard(matchId: string): Promise<void> {
  const { error } = await supabase.rpc("release_match_to_board", { _match_id: matchId });
  if (error) throw error;
}

/** What a QR code on a match card should hold. ScoreCaller only needs the
 *  token; the URL form leaves room for a universal link later. */
export function courtLinkUrl(token: string, origin = window.location.origin): string {
  return `${origin}/court/${encodeURIComponent(token)}`;
}

/** Validate the JSON in rr_matches.live_score. Returns null for anything
 *  that isn't a well-formed board score. */
export function parseLiveScore(raw: unknown): LiveScore | null {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
  const r = raw as Record<string, unknown>;
  if (!isScore(r.side_a) || !isScore(r.side_b)) return null;
  const serving = r.serving_side === "a" || r.serving_side === "b" ? r.serving_side : null;
  const server = r.server_number === 1 || r.server_number === 2 ? r.server_number : null;
  return {
    side_a: r.side_a,
    side_b: r.side_b,
    serving_side: serving,
    server_number: server,
    game_over: r.game_over === true,
    seq: typeof r.seq === "number" ? r.seq : null,
    device_id: typeof r.device_id === "string" ? r.device_id : null,
    link_id: typeof r.link_id === "string" ? r.link_id : null,
    updated_at: typeof r.updated_at === "string" ? r.updated_at : "",
  };
}

/** The board's score to show on a match, or null when the organizer's
 *  record should be shown instead. The organizer always wins: once the
 *  match is locked, finished, or has a typed score, the board's number is
 *  hidden. */
export function displayLiveScore(match: MatchRow): LiveScore | null {
  if (match.board_locked) return null;
  if (match.status !== "scheduled" && match.status !== "in_progress") return null;
  if (match.scores != null) return null;
  return parseLiveScore(match.live_score);
}

function isScore(v: unknown): v is number {
  return typeof v === "number" && Number.isInteger(v) && v >= 0 && v <= 99;
}
