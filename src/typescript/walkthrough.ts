import { z } from 'zod'

const MAX_STEPS = 20
export const walkthroughSteps = z
	.array(z.object({ caption: z.string().trim().min(1), say: z.string().trim().min(1) }))
	.min(1)
	.max(MAX_STEPS)

type Owner = string | null
type Plan = { id: string; total: number }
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
	rememberWalkthrough(job, { id: event.id, total: event.total })
	if (!event.reread) return null
	return (
		`[Zen walkthrough: Re-read the screen for step ${event.index} of ${event.total}, ` +
		`${JSON.stringify(event.caption)}. The planned instruction is ${JSON.stringify(event.say)}. ` +
		'Adapt to what is visible and call point_at with this step. Let the person do the step. ' +
		'End the turn after pointing and wait for Zen to send the next update.]'
	)
}
