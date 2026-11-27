<?php

declare(strict_types=1);

namespace Tests\Feature;

use Tests\TestCase;

/** GET /docs is Swagger UI for the contract the app serves itself (GET /openapi.yaml). */
final class SwaggerDocsTest extends TestCase
{
    public function test_the_docs_page_loads_swagger_ui_for_our_own_contract(): void
    {
        $this->get('/docs')
            ->assertOk()
            ->assertHeader('Content-Type', 'text/html; charset=utf-8')
            ->assertSee('swagger-ui-bundle.js', false)
            ->assertSee("url: '/openapi.yaml'", false);

        $this->get('/openapi.yaml')->assertOk()->assertSee('openapi: 3.1.0', false);
        $this->getJson('/')->assertOk()->assertJsonPath('docs', url('/docs'));
    }
}
