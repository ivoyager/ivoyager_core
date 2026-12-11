// _spectral_band.gdshaderinc
// This file is part of I, Voyager
// https://ivoyager.dev
// *****************************************************************************
// Copyright 2019-2026 Charlie Whitfield
// I, Voyager is a registered trademark of Charlie Whitfield in the US
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
// *****************************************************************************
// A project's hook for drawing a lit surface in a spectral band other than V, on the surface
// and band-pattern shaders. Core sets none of these uniforms and the defaults change nothing;
// a project reaches the materials through IVShellsModel.material_built_callbacks.
//
// band_albedo() takes the map's linear reflectance before any photometry, so the disc law,
// the shadows and the coverage all apply to what it returns; band_finish() goes after every
// emission term and before the coverage fade, and takes that same reflectance again.

uniform mat4 band_albedo_transform = mat4(1.0); // on (rgb, 1): a color matrix with an offset
uniform float band_emission_scale = 1.0; // on every emission term the shader draws
uniform vec3 band_luminance = vec3(0.0); // cd/m², a glow, through iv_emission_luminance_scale
// On (rgb, 1) of the reflectance, as band_albedo_transform: what band_luminance is multiplied
// by, texel by texel. The default is 1 everywhere, an even glow.
uniform mat4 band_luminance_transform = mat4(vec4(0.0), vec4(0.0), vec4(0.0), vec4(1.0));
uniform float band_specular_scale = 1.0;


vec3 band_albedo(vec3 albedo) {
	return max((band_albedo_transform * vec4(albedo, 1.0)).rgb, vec3(0.0));
}


void band_finish(inout vec3 emission, inout float specular, vec3 reflectance,
		float emission_luminance_scale) {
	vec3 glow = band_luminance
			* max((band_luminance_transform * vec4(reflectance, 1.0)).rgb, vec3(0.0));
	emission = emission * band_emission_scale + glow * emission_luminance_scale;
	specular *= band_specular_scale;
}
