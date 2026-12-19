import { runStudio3dGeometryJob } from './run_studio_3d_geometry_job.mjs';
import { runnerPayloadSha256 } from './web_application_runner_packet.mjs';
import { runStudio3dBoxJob } from './run_studio_3d_box_job.mjs';
import { decodeWebAppJob, encodeRunnerBase64, encodeWebAppResult } from './web_application_runner_packet.mjs';

export async function runEncryptedStudioCadJob({ input, ticket, privateKey, authorizationKey }) {
  const job = await decodeWebAppJob({ privateKey, authorizationKey, ticket, input });
  const { source, checks } = job;
  if (source?.kind === 'cad_geometry' && Object.keys(source).length === 2 && Array.isArray(checks) && checks.length === 0) {
    const result = await runStudio3dGeometryJob(source.geometry, { compact: true });
    const scad = new TextEncoder().encode(result.scad);
    const vertices = [...new TextDecoder().decode(result.stl).matchAll(/^\s*vertex\s+(\S+)\s+(\S+)\s+(\S+)\s*$/gm)].map(match => match.slice(1).map(Number));
    const stl = new Uint8Array(84 + vertices.length / 3 * 50);
    if (stl.length > 65536) throw new RangeError('CAD mesh exceeds storage limit');
    const view = new DataView(stl.buffer);
    view.setUint32(80, vertices.length / 3, true);
    for (let i = 0; i < vertices.length; i++) {
      const offset = 84 + Math.floor(i / 3) * 50 + 12 + i % 3 * 12;
      vertices[i].forEach((value, axis) => view.setFloat32(offset + axis * 4, value, true));
      if (i % 3 === 2) {
        const [a,b,c] = vertices.slice(i - 2, i + 1);
        const u = b.map((n,j) => n-a[j]), v = c.map((n,j) => n-a[j]);
        const normal = [u[1]*v[2]-u[2]*v[1],u[2]*v[0]-u[0]*v[2],u[0]*v[1]-u[1]*v[0]];
        const length = Math.hypot(...normal);
        normal.forEach((value, axis) => view.setFloat32(offset - 36 + axis * 4, value / length, true));
      }
    }
    const files = await Promise.all([['box.scad','text/plain',scad],['box.stl','model/stl',stl]].map(async ([name,mediaType,data]) => ({ name,mediaType,bytes:data.length,sha256:await runnerPayloadSha256(data) })));
    const manifest = { version: 1, kind: 'cad', shape: 'geometry', unit: 'mm', geometry: source.geometry,
      verification: result.manifest.verification, boundsMm: result.manifest.boundsMm, files };
    return encodeWebAppResult({ publicKey: job.resultPublicKey, authorizationKey, ticket, jobSha256: job.jobSha256,
      result: { manifest, scad: encodeRunnerBase64(scad), stl: encodeRunnerBase64(stl) } });
  }
  if (!['cad_open_box', 'cad_tapered_box'].includes(source?.kind) || Object.keys(source).length !== 2 ||
      !Array.isArray(checks) || checks.length !== 0) {
    throw new Error('Invalid CAD runner job');
  }
  if ((source.kind === 'cad_tapered_box') !== Object.hasOwn(source.parameters, 'baseWidth')) {
    throw new Error('CAD job shape mismatch');
  }
  const { manifest, scad, stl } = await runStudio3dBoxJob(source.parameters);
  return encodeWebAppResult({
    publicKey: job.resultPublicKey, authorizationKey, ticket, jobSha256: job.jobSha256,
    result: { manifest, scad: encodeRunnerBase64(scad), stl: encodeRunnerBase64(stl) },
  });
}
