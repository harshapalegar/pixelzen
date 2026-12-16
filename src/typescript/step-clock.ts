// Where a request's time went between thinking and doing: one `steps:` line per request that used tools, which
// Scripts/latency-report.sh summarizes. A 78 s "play a song" request was ~35 s of model calls and one 17.8 s command;
// this line shows that at a glance (docs/zen/SPEED-PLAN.md R1).

const seconds = (ms: number) => (ms / 1000).toFixed(1)

export class StepClock {
	private startedAt: number | null = null
	private open = new Map<string, { name: string; at: number }>()
	private count = 0
	private toolMs = 0
	private longest = { name: '', ms: 0 }

	constructor(private readonly now: () => number = () => performance.now()) {}

	/** A new request. */
	start() {
		this.startedAt = this.now()
		this.open.clear()
		this.count = 0
		this.toolMs = 0
		this.longest = { name: '', ms: 0 }
	}

	toolStarted({ id, name }: { id: string; name: string }) {
		this.open.set(id, { name, at: this.now() })
	}

	toolFinished({ id }: { id: string }) {
		const started = this.open.get(id)
		if (started == null) return
		this.open.delete(id)
		const ms = this.now() - started.at
		this.count += 1
		this.toolMs += ms
		if (ms > this.longest.ms) this.longest = { name: started.name, ms }
	}

	/** `steps: 9 tools in 78.4 s · model 61.2 s · tools 17.2 s · longest 12.1 s (exec_command)`, or null with no tools. */
	summary(): string | null {
		if (this.count === 0 || this.startedAt == null) return null
		const total = this.now() - this.startedAt
		return (
			`steps: ${this.count} tools in ${seconds(total)} s · model ${seconds(Math.max(0, total - this.toolMs))} s · ` +
			`tools ${seconds(this.toolMs)} s · longest ${seconds(this.longest.ms)} s (${this.longest.name})`
		)
	}
}
