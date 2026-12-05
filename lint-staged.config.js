const fs = require("node:fs");

function getTscCommand() {
  if (fs.existsSync("node_modules/typescript/bin/tsc6")) {
    return "node node_modules/typescript/bin/tsc6 --noEmit";
  }
  if (fs.existsSync("node_modules/typescript/bin/tsc")) {
    return "node node_modules/typescript/bin/tsc --noEmit";
  }
  return "tsc --noEmit";
}

function quoteFiles(files) {
  return files.map((file) => `"${file}"`).join(" ");
}

module.exports = {
  // Format and lint staged web/E2E JS/TS files sequentially
  "{src,e2e}/**/*.{js,jsx,ts,tsx}": (files) => [
    `npx prettier --write ${quoteFiles(files)}`,
    `node node_modules/eslint/bin/eslint.js --no-warn-ignored --fix ${quoteFiles(files)}`,
  ],

  // Format staged scripts and non-JS/TS web assets
  "scripts/**/*.{js,ts}": (files) => `npx prettier --write ${quoteFiles(files)}`,
  "{src,e2e}/**/*.{css,json,md}": (files) =>
    `npx prettier --write ${quoteFiles(files)}`,

  // Typecheck only when TypeScript files are staged
  "{src,e2e}/**/*.{ts,tsx}": () => getTscCommand(),

  // Format only staged Dart files
  "mobile/**/*.dart": (files) => `dart format ${quoteFiles(files)}`,

  // Run Flutter static analysis only when Dart/pubspec files are staged
  "mobile/**/*.{dart,yaml}": () => 'sh -c "cd mobile && flutter analyze"',
};
