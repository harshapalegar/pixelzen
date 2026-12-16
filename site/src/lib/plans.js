// PixelZen is free. Every account gets one plan, "free", the first time it signs in on a Mac (accounts.js
// entitlement). The plan still has a Mac limit so a stolen session can't fan out to hundreds of Macs, but it's high
// enough that nobody meets it; a Mac unseen for STALE_DAYS frees its slot by itself.
//
// Licenses made before PixelZen went free (solo, household, team) were turned into free plans by migration 0012.

export const FREE_PLAN = "free";
export const FREE_MAX_DEVICES = 10;

export const PLANS = {
  free:      { name: "Free",      devices: FREE_MAX_DEVICES },
  // Plans sold before PixelZen went free. Migration 0012 moved every license onto "free"; the names stay so an old
  // row or token still reads well.
  solo:      { name: "Solo",      devices: 1 },
  household: { name: "Household", devices: 3 },
  team:      { name: "Team",      devices: 5 },
};

/** A free plan never ends; this is what its paid_until says (1 Jan 2100). */
export const FOREVER = 4102444800;
export const GRACE_DAYS = 3;                 // a plan with an end date keeps working this long past it

export const TOKEN_TTL_DAYS = 60;            // an offline Mac keeps working this long without checking in
export const RECHECK_DAYS = 1;               // the app checks in about this often (and after each update)
export const STALE_DAYS = 90;                // a Mac unseen this long frees its slot
export const MOVES_PER_YEAR = 3;             // "move to this Mac" without asking support

export function isPlan(plan) {
  return Object.prototype.hasOwnProperty.call(PLANS, plan);
}
