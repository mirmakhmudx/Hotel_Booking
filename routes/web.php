<?php

use Illuminate\Support\Facades\Route;

// The hotel app is an HTTP API (routes/api.php). The front page only says where the contract is.
Route::get('/', fn () => response()->json([
    'app' => 'Hotel booking API',
    'contract' => url('/openapi.yaml'),
    'endpoints' => ['GET /rooms/availability', 'POST /reservations', 'DELETE /reservations/{id}', 'GET /stats'],
]));
