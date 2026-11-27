<?php

use Illuminate\Support\Facades\Route;

// The hotel app is an HTTP API (routes/api.php). The front page only says where the contract is.
Route::get('/', fn () => response()->json([
    'app' => 'Hotel booking API',
    'contract' => url('/openapi.yaml'),
    'docs' => url('/docs'),
    'endpoints' => ['GET /rooms/availability', 'POST /reservations', 'DELETE /reservations/{id}', 'GET /stats'],
]));

// Swagger UI for docs/openapi.yaml: read the contract and try every request from the browser.
// The page itself is loaded from the unpkg CDN, so the browser needs internet; the API does not.
// Every request goes to the address the page was opened on (localhost or 127.0.0.1, any port),
// not to the "servers" URL in the file, so "Try it out" never hits a cross-origin wall.
Route::get('/docs', fn () => response(<<<'HTML'
<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>Hotel booking API · Swagger UI</title>
  <link rel="stylesheet" href="https://unpkg.com/swagger-ui-dist@5.17.14/swagger-ui.css">
</head>
<body>
  <div id="swagger-ui"></div>
  <script src="https://unpkg.com/swagger-ui-dist@5.17.14/swagger-ui-bundle.js"></script>
  <script>
    window.ui = SwaggerUIBundle({
      url: '/openapi.yaml',
      dom_id: '#swagger-ui',
      tryItOutEnabled: true,
      displayRequestDuration: true,
      requestInterceptor: (request) => {
        request.url = request.url.replace(/^https?:\/\/[^/]+/, window.location.origin);
        return request;
      },
    });
  </script>
</body>
</html>
HTML, 200, ['Content-Type' => 'text/html; charset=utf-8']));
