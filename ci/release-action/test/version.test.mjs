import assert from "node:assert";
import test from "node:test";

import { pickLatestTag } from "../src/version.mjs";

test("the moving v1 tag is not a release", () => {
  const refs = ["refs/tags/v0.10.0", "refs/tags/v1", "refs/tags/v1.0.0", "refs/tags/v0.9.0"];
  assert.strictEqual(pickLatestTag(refs), "v1.0.0");
  assert.strictEqual(pickLatestTag(["refs/tags/v1"]), null);
});
