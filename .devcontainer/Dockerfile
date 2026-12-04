# syntax=docker/dockerfile:1@sha256:4edf897a3ffa55b89f906fc8cc78afdb3f1834cc9c7083565e611a8a7d5fe99e
FROM ghcr.io/devakesu/dev-flutter-base:24.04@sha256:012f7b960c1fb40bebc6902b28b3d7a5ec5beffcbf77181182541d119c5f06bb

USER root

ENV PLAYWRIGHT_BROWSERS_PATH="/home/vscode/.cache/ms-playwright"

RUN mkdir -p /home/vscode/.cache/ms-playwright \
             /workspaces/GhostClass/mobile/.dart_tool \
             /workspaces/GhostClass/mobile/build \
    && chown -R vscode:vscode /home/vscode /workspaces \
    && ln -sfn /workspaces/GhostClass /ghostclass

USER vscode

RUN SETTINGS='{ \
        "remote.forwardAgent": true, \
        "dart.flutterSdkPath": "/opt/flutter", \
        "editor.formatOnSave": true, \
        "editor.defaultFormatter": "esbenp.prettier-vscode", \
        "[dart]": { "editor.defaultFormatter": "Dart-Code.dart-code", "editor.formatOnSave": true }, \
        "[typescript]": { "editor.defaultFormatter": "esbenp.prettier-vscode" }, \
        "[typescriptreact]": { "editor.defaultFormatter": "esbenp.prettier-vscode" }, \
        "[javascript]": { "editor.defaultFormatter": "esbenp.prettier-vscode" }, \
        "[javascriptreact]": { "editor.defaultFormatter": "esbenp.prettier-vscode" }, \
        "[json]": { "editor.defaultFormatter": "esbenp.prettier-vscode" }, \
        "[jsonc]": { "editor.defaultFormatter": "esbenp.prettier-vscode" }, \
        "editor.codeActionsOnSave": { "source.organizeImports": "explicit", "source.fixAll.eslint": "explicit" }, \
        "js/ts.tsdk.path": "node_modules/typescript/lib", \
        "js/ts.inlayHints.variableTypes.enabled": true, \
        "js/ts.inlayHints.functionLikeReturnTypes.enabled": true, \
        "js/ts.inlayHints.parameterNames.enabled": "all", \
        "eslint.validate": ["javascript", "javascriptreact", "typescript", "typescriptreact"], \
        "errorlens.enabled": true \
    }' \
    && for dir in .antigravity-server .antigravity-ide-server .vscode-server .cursor-server; do \
         echo "$SETTINGS" > "$HOME/$dir/data/Machine/settings.json"; \
       done

USER root
COPY --chown=vscode:vscode --chmod=755 init_workspace.sh /home/vscode/init_workspace.sh
RUN sed -i 's/\r$//' /home/vscode/init_workspace.sh

USER vscode
WORKDIR /workspaces/GhostClass
EXPOSE 3000 8000 8181 54321 54322 54323 4000 5001 8080 9099
CMD ["sleep", "infinity"]
