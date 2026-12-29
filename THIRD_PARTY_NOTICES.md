# Third-party notices

CCS fMRI Studio's own source code is released under the [MIT License](LICENSE).
The components below belong to other people and keep their own licences. In the
app, the full licence texts are on the **Licences** page (the ⓘ button in the top bar).

## Shipped inside the app

| Component | Licence | Full text |
| :--- | :--- | :--- |
| Rust crates compiled into `ccs_fmri_core` and `bench_denoise` | MIT, Apache-2.0, BSD, Zlib and similar | `assets/licenses/RUST_LICENSES.txt` |
| Rust standard library, © The Rust Project Developers | MIT or Apache-2.0 | <https://github.com/rust-lang/rust/blob/master/COPYRIGHT> |
| Flutter engine, Dart packages, Material and Cupertino icon fonts | BSD-3-Clause, MIT and similar | Collected by Flutter; shown on the Licences page |
| `dbus` Dart package (unmodified) | MPL-2.0 | Shown on the Licences page; source at <https://pub.dev/packages/dbus> |
| MNI152NLin2009cAsym template and brain masks, from [TemplateFlow](https://www.templateflow.org), © 1993–2004 Louis Collins, McConnell Brain Imaging Centre, Montreal Neurological Institute, McGill University | Permissive (HPND-style) | `assets/templates/tpl-MNI152NLin2009cAsym/LICENSE` |
| Schaefer 2018 atlas (400 parcels, 7 networks) in MNI152NLin2009cAsym space, © 2016 Computational Brain Imaging Group (CBIG), from TemplateFlow | MIT | `assets/templates/tpl-MNI152NLin2009cAsym/LICENSE.Schaefer2018` |

The template files are unmodified copies from TemplateFlow. References: Fonov et al. (2011),
[doi:10.1016/j.neuroimage.2010.07.033](https://doi.org/10.1016/j.neuroimage.2010.07.033);
Schaefer et al. (2018), [doi:10.1093/cercor/bhx179](https://doi.org/10.1093/cercor/bhx179).

## Downloaded to the user's computer when needed (not shipped)

| Component | Licence |
| :--- | :--- |
| **MNI152NLin6Asym template (default template), from TemplateFlow** | **[FSL licence](https://fsl.fmrib.ox.ac.uk/fsl/docs/license.html): non-commercial use only** |
| `uv` | MIT or Apache-2.0 |
| `dcm2niix` | BSD-2-Clause, with components under their own licences |
| Python packages listed in `python_sidecar/uv.lock` (ANTsPy, nilearn, nibabel, NumPy, SciPy and others) | Permissive (Apache-2.0, BSD, MIT, PSF and similar); `certifi` is MPL-2.0. Each package installs its own licence file. |
| Schaefer 2018 atlas in FSL MNI152 space (fetched by nilearn) | MIT |

### ⚠️ Non-commercial restriction on the default template

The default template, MNI152NLin6Asym, is **not** covered by the MIT License. The FSL
licence allows non-commercial use only, and it counts paid services to outside
organisations as commercial use. For commercial use, either:

- contact Oxford University Innovation (<fsl@innovation.ox.ac.uk>) for a licence, or
- select the bundled **MNI152NLin2009cAsym** template (`mni152_2009c_adult`). This
  option has **not yet been validated** in CCS fMRI Studio.

The older-adult, paediatric, CT and custom template options also use MNI152NLin6Asym for
brain extraction and the output grid, so the same restriction applies to them.

## Updating these notices

After changing Rust dependencies, regenerate the crate licences with
[`cargo-about`](https://github.com/EmbarkStudios/cargo-about):

```bash
cd rust && cargo about generate --locked --fail about.hbs -o ../assets/licenses/RUST_LICENSES.txt
```
