// The few of vitest's matchers the tests taken from Isbell use, on node:test.
import assert from "node:assert/strict";

/** Whether `actual` has everything `expected` has (objects in part, arrays whole). */
function matches(actual: unknown, expected: unknown): boolean {
  if (Array.isArray(expected)) {
    return Array.isArray(actual) && actual.length === expected.length && expected.every((e, i) => matches(actual[i], e));
  }
  if (expected && typeof expected === "object") {
    return !!actual && typeof actual === "object"
      && Object.entries(expected).every(([k, v]) => matches((actual as Record<string, unknown>)[k], v));
  }
  return Object.is(actual, expected);
}

export function expect(actual: unknown) {
  return {
    toBe: (expected: unknown) => assert.equal(actual, expected),
    toEqual: (expected: unknown) => assert.deepEqual(actual, expected),
    toContain: (part: string) => assert.ok(String(actual).includes(part), `expected ${String(actual)} to contain ${part}`),
    not: {
      toBe: (other: unknown) => assert.notEqual(actual, other),
      toContain: (part: string) => assert.ok(!String(actual).includes(part), `expected ${String(actual)} not to contain ${part}`),
    },
    toBeUndefined: () => assert.equal(actual, undefined),
    toMatchObject: (expected: unknown) =>
      assert.ok(matches(actual, expected), `expected ${JSON.stringify(actual)} to match ${JSON.stringify(expected)}`),
  };
}
