import { z } from 'zod'

const MAX_STEPS = 20
export const walkthroughSteps = z
	.array(z.object({ caption: z.string().trim().min(1), say: z.string().trim().min(1) }))
	.min(1)
	.max(MAX_STEPS)

type Owner = string | null
type Plan = {
	id: string
	total: number
	/** The step it's at, from 1. */
	index: number
	state: 'running' | 'paused' | 'failed'
	/** Each step's caption; null for those this brain hasn't heard (it started after the plan). */
	captions: (string | null)[]
}
const plans = new Map<Owner, Plan>()

export function rememberWalkthrough(job: Owner, plan: Plan) {
	plans.set(job, plan)
}

export function forgetWalkthrough(job: Owner) {
	plans.delete(job)
}

export function checkWalkthroughStep(job: Owner, step: { index: number; total: number }) {
	const plan = plans.get(job)
	if (plan == null) return { error: 'Call guide_steps before using point_at with a step.' } as const
	if (!Number.isInteger(step.index) || step.index < 1 || step.index > plan.total || step.total !== plan.total) {
		return { error: `point_at needs a step index from 1 to ${plan.total} and total ${plan.total}.` } as const
	}
	return { id: plan.id } as const
}

/** The engine pointed at a step: after something the user said that can be any of them, and the plan follows. */
export function walkthroughAt(job: Owner, { id, index }: { id: string; index: number }) {
	const plan = plans.get(job)
	if (plan == null || plan.id !== id) return
	plans.set(job, { ...plan, index, state: 'running' })
}

/**
 * Where the open walkthrough is, for a request that comes while there is one (null: none). Without it the engine
 * didn't know of a step that failed or a walkthrough that paused: "continue with the others" went on without the plan,
 * which stayed in the notch, paused at step 1 (docs/zen/MULTITASK-PLAN.md, B2).
 */
export function walkthroughNote(job: Owner): string | null {
	const plan = plans.get(job)
	if (plan == null) return null
	const steps = plan.captions.map((caption, i) => (caption == null ? null : `${i + 1} ${JSON.stringify(caption)}`))
	const state =
		plan.state === 'paused'
			? ' (paused: they went to another app)'
			: plan.state === 'failed'
				? " (Zen couldn't see that it worked; it may have)"
				: ''
	return (
		`[A walkthrough is open, at step ${plan.index} of ${plan.total}${state}. ` +
		`Steps: ${steps.filter((step) => step != null).join(', ')}. ` +
		"If they're going on with it, or say a step is done, re-read the screen and call point_at with " +
		`step {index, total: ${plan.total}} for the step they're ready for, skipping any already done. ` +
		'If they ask for something else, do that and leave the walkthrough.]'
	)
}

export type WalkthroughEvent = {
	kind: 'stepDone' | 'stepSkipped' | 'stepChanged' | 'paused' | 'resumed' | 'failed' | 'finished'
	id: string
	job?: string
	index: number
	total: number
	previousIndex: number
	caption: string
	say: string
	message?: string
	reread: boolean
}

/** Synchronize the plan and return the next engine instruction, if the app requested a re-read. */
export function applyWalkthroughEvent(event: WalkthroughEvent): string | null {
	const job = event.job ?? null
	const plan = plans.get(job)
	// A paused record can replace a previous thread's record when it is selected or restored.
	if (plan != null && plan.id.toLowerCase() !== event.id.toLowerCase() && event.kind !== 'paused') return null
	if (event.kind === 'finished') {
		forgetWalkthrough(job)
		return null
	}
	const captions =
		plan != null && plan.id.toLowerCase() === event.id.toLowerCase() && plan.total === event.total
			? [...plan.captions]
			: Array<string | null>(event.total).fill(null)
	captions[event.index - 1] = event.caption
	const state = event.kind === 'paused' ? 'paused' : event.kind === 'failed' ? 'failed' : 'running'
	rememberWalkthrough(job, { id: event.id, total: event.total, index: event.index, state, captions })
	if (!event.reread) return null
	return (
		`[Zen walkthrough: Re-read the screen for step ${event.index} of ${event.total}, ` +
		`${JSON.stringify(event.caption)}. The planned instruction is ${JSON.stringify(event.say)}. ` +
		'Adapt to what is visible and call point_at with this step. Let the person do the step. ' +
		'End the turn after pointing and wait for Zen to send the next update.]'
	)
}
