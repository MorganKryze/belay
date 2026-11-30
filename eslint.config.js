import js from "@eslint/js";
import { defineConfig } from "eslint/config";
import tseslint from "typescript-eslint";

export default defineConfig(
  {
    ignores: [
      "**/dist/**",
      "**/.build/**",
      "**/dev-dist/**",
      "**/coverage/**",
      "**/playwright-report/**",
      "**/test-results/**",
      "apps/server/drizzle/**",
      "apps/web/src/components/ui/**",
      "apps/web/public/**",
      // The Gradle project holds a copy of the built web app and Gradle output.
      "apps/mobile/android/**",
    ],
  },
  js.configs.recommended,
  tseslint.configs.strict,
  // Non-null assertions after a check the type system cannot follow (first row of an
  // INSERT … RETURNING, the #root element) read better than a runtime guard that never fires.
  { rules: { "@typescript-eslint/no-non-null-assertion": "off" } },
  // cn is the project's wrapper (it knows the --text-* steps); the bare package would drop them.
  {
    files: ["apps/web/**/*.{ts,tsx}"],
    ignores: ["apps/web/src/lib/utils.ts"],
    rules: {
      "no-restricted-imports": [
        "error",
        { paths: [{ name: "cn", message: "use cn from @/lib/utils" }] },
      ],
    },
  },
  // The one fetch that works while local reaches the instance for an attach only: its sync, its
  // identity, its consent and its sign-out. No screen or other module may import it. A block of
  // its own: the cn block's exemption for lib/utils.ts must not exempt it here. ESLint keeps one
  // options list per rule, so the cn path is repeated for the files both blocks match.
  {
    files: ["apps/web/**/*.{ts,tsx}"],
    ignores: [
      "apps/web/src/lib/platform.ts",
      "apps/web/src/lib/platform.test.ts",
      "apps/web/src/sync/attach.ts",
    ],
    rules: {
      "no-restricted-imports": [
        "error",
        {
          paths: [{ name: "cn", message: "use cn from @/lib/utils" }],
          patterns: [
            {
              group: [
                "@/lib/platform",
                "@/lib/platform.js",
                "@/lib/platform.ts",
                "**/lib/platform",
                "**/lib/platform.js",
                "**/lib/platform.ts",
                "./platform",
                "./platform.js",
                "./platform.ts",
              ],
              importNames: ["attachFetch"],
              message: "attachFetch is the attach's own: sync/attach.ts only",
            },
          ],
        },
      ],
    },
  },
  // lib/utils.ts is cn's own home: only there may it import the bare package.
  {
    files: ["apps/web/src/lib/utils.ts"],
    rules: {
      "no-restricted-imports": [
        "error",
        {
          patterns: [
            {
              group: ["@/lib/platform", "@/lib/platform.*", "./platform", "./platform.*"],
              importNames: ["attachFetch"],
              message: "attachFetch is the attach's own: sync/attach.ts only",
            },
          ],
        },
      ],
    },
  },
  // A dynamic import would hand any module the whole platform, attachFetch included. Tests mock it.
  {
    files: ["apps/web/**/*.{ts,tsx}"],
    ignores: ["apps/web/**/*.test.{ts,tsx}", "apps/web/src/sync/attach.ts"],
    rules: {
      "no-restricted-syntax": [
        "error",
        {
          selector: "ImportExpression[source.value=/(^|\\/)(lib\\/)?platform(\\.(js|ts))?$/]",
          message: "import the platform statically: attachFetch is the attach's own",
        },
        // The same path written as a template literal, with or without a placeholder in it.
        {
          selector:
            "ImportExpression > TemplateLiteral[quasis.length>0]:has(TemplateElement[value.raw=/platform/])",
          message: "import the platform statically: attachFetch is the attach's own",
        },
      ],
    },
  },
);
