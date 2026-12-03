// @ts-check
const eslint = require('@eslint/js');
const { defineConfig } = require('eslint/config');
const tseslint = require('typescript-eslint');
const angular = require('angular-eslint');

module.exports = defineConfig([
  {
    files: ['**/*.ts'],
    extends: [
      eslint.configs.recommended,
      tseslint.configs.recommended,
      tseslint.configs.stylistic,
      angular.configs.tsRecommended,
    ],
    processor: angular.processInlineTemplates,
    rules: {
      '@angular-eslint/directive-selector': [
        'error',
        {
          type: 'attribute',
          prefix: 'app',
          style: 'camelCase',
        },
      ],
      '@angular-eslint/component-selector': [
        'error',
        {
          type: 'element',
          prefix: 'app',
          style: 'kebab-case',
        },
      ],
    },
  },
  {
    files: ['**/*.html'],
    extends: [angular.configs.templateRecommended, angular.configs.templateAccessibility],
    rules: {},
  },
  {
    // Falsos positivos: a regra só olha o template e não vê o que vem de fora dele.
    // - simulador: os cards com (click) usam a diretiva appClicavel, que põe
    //   role="button", tabindex="0" e Enter/Espaço no host (shared/clicavel.directive.ts).
    // - explicacao-modal: o (click) do <dialog> só fecha ao clicar no fundo; o
    //   teclado já fecha com Esc (nativo do showModal) e há botão de fechar.
    // Só estes dois arquivos: em qualquer outro template a regra continua valendo.
    files: [
      'src/app/features/simulacao/simulador.component.html',
      'src/app/features/simulacao/explicacao-modal.component.html',
    ],
    rules: {
      '@angular-eslint/template/click-events-have-key-events': 'off',
      '@angular-eslint/template/interactive-supports-focus': 'off',
    },
  },
]);
