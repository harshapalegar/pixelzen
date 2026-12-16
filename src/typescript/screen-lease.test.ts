import { expect, test } from 'bun:test'
import { CONVERSATION, HANDS_ON_MS, IDLE_MS, ScreenLease } from './screen-lease'

test('a task alone has the screen, and keeps it while it works', () => {
	const lease = new ScreenLease()
	expect(lease.request({ owner: 'a', now: 0 })).toBeTrue()
	expect(lease.request({ owner: 'a', now: 1_000 })).toBeTrue()
	expect(lease.owner).toBe('a')
})

test('a second task waits until the first ends', () => {
	const lease = new ScreenLease()
	lease.request({ owner: 'a', now: 0 })
	expect(lease.request({ owner: 'b', now: 100 })).toBeFalse()
	expect(lease.queue).toEqual(['b'])
	// The first goes on working: the second still waits, however often it asks.
	expect(lease.request({ owner: 'a', now: 5_000 })).toBeTrue()
	expect(lease.request({ owner: 'b', now: 5_100 })).toBeFalse()
	expect(lease.queue).toEqual(['b'])
	lease.release({ owner: 'a' })
	expect(lease.request({ owner: 'b', now: 5_200 })).toBeTrue()
	expect(lease.owner).toBe('b')
	expect(lease.queue).toEqual([])
})

test('a holder that has left the screen alone for 20 seconds gives way to a task that waits', () => {
	const lease = new ScreenLease()
	lease.request({ owner: 'a', now: 0 })
	lease.used({ owner: 'a', now: 1_000 })
	expect(lease.request({ owner: 'b', now: 1_000 + IDLE_MS - 1 })).toBeFalse()
	expect(lease.request({ owner: 'b', now: 1_000 + IDLE_MS })).toBeTrue()
	// The first comes back: now it waits.
	expect(lease.request({ owner: 'a', now: 1_000 + IDLE_MS + 10 })).toBeFalse()
	expect(lease.queue).toEqual(['a'])
})

test('a holder coming back after a long pause keeps the screen when nobody waits', () => {
	const lease = new ScreenLease()
	lease.request({ owner: 'a', now: 0 })
	expect(lease.request({ owner: 'a', now: 10 * IDLE_MS })).toBeTrue()
})

test('it counts idle time from the end of the last action, not its start', () => {
	const lease = new ScreenLease()
	lease.request({ owner: 'a', now: 0 })
	// Typing a long text took 30 seconds.
	lease.used({ owner: 'a', now: 30_000 })
	expect(lease.request({ owner: 'b', now: 31_000 })).toBeFalse()
})

test('tasks in line get the screen in the order they asked', () => {
	const lease = new ScreenLease()
	lease.request({ owner: 'a', now: 0 })
	lease.request({ owner: 'b', now: 1 })
	lease.request({ owner: 'c', now: 2 })
	lease.release({ owner: 'a' })
	// The last in line asks first: it's still not its turn.
	expect(lease.request({ owner: 'c', now: 3 })).toBeFalse()
	expect(lease.request({ owner: 'b', now: 4 })).toBeTrue()
	lease.release({ owner: 'b' })
	expect(lease.request({ owner: 'c', now: 5 })).toBeTrue()
})

test('your own requests never wait, and the task waits until you are done', () => {
	const lease = new ScreenLease()
	lease.request({ owner: 'a', now: 0 })
	expect(lease.request({ owner: CONVERSATION, now: 100 })).toBeTrue()
	expect(lease.owner).toBe(CONVERSATION)
	expect(lease.request({ owner: 'a', now: 200 })).toBeFalse()
	lease.release({ owner: CONVERSATION })
	expect(lease.request({ owner: 'a', now: 300 })).toBeTrue()
})

test('your turn left alone for 20 seconds frees the screen for a task too', () => {
	const lease = new ScreenLease()
	lease.request({ owner: CONVERSATION, now: 0 })
	lease.used({ owner: CONVERSATION, now: 0 })
	expect(lease.request({ owner: 'a', now: IDLE_MS - 1 })).toBeFalse()
	expect(lease.request({ owner: 'a', now: IDLE_MS })).toBeTrue()
	// And you take it straight back.
	expect(lease.request({ owner: CONVERSATION, now: IDLE_MS + 1 })).toBeTrue()
})

test('a task that stops waiting leaves the line', () => {
	const lease = new ScreenLease()
	lease.request({ owner: 'a', now: 0 })
	lease.request({ owner: 'b', now: 1 })
	lease.request({ owner: 'c', now: 2 })
	lease.release({ owner: 'b' })
	expect(lease.queue).toEqual(['c'])
	lease.release({ owner: 'a' })
	expect(lease.request({ owner: 'c', now: 3 })).toBeTrue()
})

test("letting go of a screen you don't hold changes nothing", () => {
	const lease = new ScreenLease()
	lease.request({ owner: 'a', now: 0 })
	lease.used({ owner: 'a', now: 0 })
	lease.release({ owner: 'b' })
	lease.used({ owner: 'b', now: 50_000 })
	expect(lease.owner).toBe('a')
	expect(lease.request({ owner: 'c', now: 50_000 })).toBeTrue() // a's idle time wasn't reset by b
})

test('an action under way is not leaving the screen alone, however long it takes', () => {
	const lease = new ScreenLease()
	lease.request({ owner: 'a', now: 0 })
	// Typing a long text, or the app slow to answer: nobody else types into the middle of it.
	expect(lease.request({ owner: 'b', now: 3 * IDLE_MS })).toBeFalse()
	lease.used({ owner: 'a', now: 3 * IDLE_MS + 100 })
	expect(lease.request({ owner: 'b', now: 3 * IDLE_MS + 200 })).toBeFalse()
	expect(lease.request({ owner: 'b', now: 4 * IDLE_MS + 100 })).toBeTrue()
})

test('two actions under way at once: the screen is in use until both are over', () => {
	const lease = new ScreenLease()
	lease.request({ owner: 'a', now: 0 })
	lease.request({ owner: 'a', now: 1 })
	lease.used({ owner: 'a', now: 2 })
	expect(lease.request({ owner: 'b', now: 2 * IDLE_MS })).toBeFalse()
	lease.used({ owner: 'a', now: 2 * IDLE_MS })
	expect(lease.request({ owner: 'b', now: 3 * IDLE_MS })).toBeTrue()
})

test("what the one before had under way stops counting once the screen changes hands", () => {
	const lease = new ScreenLease()
	lease.request({ owner: 'a', now: 0 })
	lease.request({ owner: CONVERSATION, now: 10 }) // you, while a's action is under way
	lease.used({ owner: CONVERSATION, now: 20 })
	lease.used({ owner: 'a', now: 30 }) // a's ends: the screen isn't a's now
	expect(lease.owner).toBe(CONVERSATION)
	// Your turn, left alone: a task in line may have it.
	expect(lease.request({ owner: 'b', now: 20 + IDLE_MS })).toBeTrue()
})

test('when the user takes the mouse back, the next task in line leaves it to them a while', () => {
	const lease = new ScreenLease()
	lease.request({ owner: 'a', now: 0 })
	expect(lease.request({ owner: 'b', now: 100 })).toBeFalse()
	lease.userTook({ now: 1_000 })
	// The app answers the one they took it from (with a refusal): it doesn't wait for that.
	expect(lease.request({ owner: 'a', now: 1_100 })).toBeTrue()
	lease.release({ owner: 'a' })
	expect(lease.request({ owner: 'b', now: 1_200 })).toBeFalse()
	expect(lease.request({ owner: CONVERSATION, now: 1_300 })).toBeTrue()
	lease.release({ owner: CONVERSATION })
	expect(lease.request({ owner: 'b', now: 1_000 + HANDS_ON_MS - 1 })).toBeFalse()
	expect(lease.request({ owner: 'b', now: 1_000 + HANDS_ON_MS })).toBeTrue()

	// Told to go on, nobody waits that out.
	lease.userTook({ now: 50_000 })
	lease.release({ owner: 'b' })
	expect(lease.request({ owner: 'c', now: 50_100 })).toBeFalse()
	lease.userGaveBack()
	expect(lease.request({ owner: 'c', now: 50_200 })).toBeTrue()
})
