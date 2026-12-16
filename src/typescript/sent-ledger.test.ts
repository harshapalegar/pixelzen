import { describe, expect, test } from 'bun:test'
import { mkdtemp, readFile, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { Command, type SentItem } from './protocol'
import { makeSentLedger, PENDING_MS, type SentLine } from './sent-ledger'

const shot: SentItem = { kind: 'screenshot', app: 'Safari', redactedFields: 2, redactedWindows: [] }
const doc: SentItem = { kind: 'document', app: 'Preview', detail: 'Q4-report.pdf, 38 pages', redactedFields: 0, redactedWindows: [] }

function recorder({ sessions }: { sessions: Record<string, string | null> }) {
	const written: SentLine[] = []
	let clock = 1_000_000
	const ledger = makeSentLedger({
		session: ({ job }) => sessions[job ?? 'conversation'] ?? null,
		now: () => clock,
		write: async ({ lines }) => void written.push(...lines),
	})
	return { ledger, written, advance: (ms: number) => (clock += ms) }
}

describe('what a thread sent', () => {
	test('the app may say what went with a result or a request; old apps leave it out', () => {
		const result = Command.parse({ type: 'controlResult', id: 'a-1', text: 'ok', isError: false, images: ['/x.jpg'], sent: [shot] })
		expect(result.type === 'controlResult' && result.sent).toEqual([shot])
		const say = Command.parse({ type: 'say', text: 'summarize this', seq: 3, sent: [doc] })
		expect(say.type === 'say' && say.sent).toEqual([doc])
		expect(Command.parse({ type: 'steer', text: 'and this', sent: [shot] }).type).toBe('steer')
		const old = Command.parse({ type: 'controlResult', id: 'a-2', text: 'ok', isError: false, images: [] })
		expect(old.type === 'controlResult' && old.sent).toBeUndefined()
		expect(() => Command.parse({ type: 'say', text: 'x', sent: [{ ...shot, kind: 'video' }] })).toThrow()
		expect(() => Command.parse({ type: 'say', text: 'x', sent: [{ ...shot, redactedFields: -1 }] })).toThrow()
	})

	test("items go under the conversation's thread, or the task's own", async () => {
		const { ledger, written } = recorder({ sessions: { conversation: 'thread-1', 'task-a': 'task-session' } })
		await ledger.record({ items: [shot], job: null })
		await ledger.record({ items: [doc], job: 'task-a' })
		expect(written).toEqual([
			{ at: new Date(1_000_000).toISOString(), sessionId: 'thread-1', ...shot },
			{ at: new Date(1_000_000).toISOString(), sessionId: 'task-session', job: 'task-a', ...doc },
		])
	})

	test('nothing sent, nothing written', async () => {
		const { ledger, written } = recorder({ sessions: { conversation: 'thread-1' } })
		await ledger.record({ items: undefined, job: null })
		await ledger.record({ items: [], job: null })
		expect(written).toEqual([])
		expect(ledger.pendingCount()).toBe(0)
	})

	test('a new conversation without its id yet: the items wait for it, in order, with the time they were sent', async () => {
		const sessions: Record<string, string | null> = { conversation: null }
		const { ledger, written, advance } = recorder({ sessions })
		await ledger.record({ items: [doc], job: null })
		advance(2000)
		await ledger.record({ items: [shot], job: null })
		expect(written).toEqual([])
		expect(ledger.pendingCount()).toBe(2)
		sessions.conversation = 'new-thread'
		await ledger.flush()
		expect(written.map((line) => [line.sessionId, line.kind, line.at])).toEqual([
			['new-thread', 'document', new Date(1_000_000).toISOString()],
			['new-thread', 'screenshot', new Date(1_002_000).toISOString()],
		])
		expect(ledger.pendingCount()).toBe(0)
	})

	test('items whose thread never comes are dropped after a while, not kept forever', async () => {
		const { ledger, written, advance } = recorder({ sessions: {} })
		await ledger.record({ items: [shot], job: 'gone-task' })
		advance(PENDING_MS + 1)
		await ledger.flush()
		expect(written).toEqual([])
		expect(ledger.pendingCount()).toBe(0)
	})

	test('a write that fails is logged and the next one still goes', async () => {
		let calls = 0
		const ledger = makeSentLedger({
			session: () => 's',
			write: async () => {
				calls += 1
				if (calls === 1) throw new Error('disk full')
			},
		})
		await ledger.record({ items: [shot], job: null })
		await ledger.record({ items: [doc], job: null })
		expect(calls).toBe(2)
	})

	test('lines land in the file as JSON, one per item', async () => {
		const dir = await mkdtemp(join(tmpdir(), 'sent-'))
		try {
			const file = join(dir, 'sent.jsonl')
			const ledger = makeSentLedger({ session: () => 'thread-9', file })
			await ledger.record({ items: [shot, doc], job: null })
			const lines = (await readFile(file, 'utf8')).trim().split('\n').map((line) => JSON.parse(line))
			expect(lines.map((line) => [line.sessionId, line.kind, line.detail])).toEqual([
				['thread-9', 'screenshot', undefined],
				['thread-9', 'document', 'Q4-report.pdf, 38 pages'],
			])
			expect(lines[0].redactedFields).toBe(2)
		} finally {
			await rm(dir, { recursive: true, force: true })
		}
	})
})
