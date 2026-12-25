/**
 * Prepara a foto do comprovante para subir.
 *
 * O arquivo mora no banco, e foto de celular passa fácil de 4 MB. Comprovante
 * é texto: reduzida para o lado maior caber em 2000px e regravada em JPEG,
 * continua legível e fica com uma fração do tamanho. PDF vai como veio.
 *
 * Se o navegador não consegue abrir a imagem (HEIC no Android, por exemplo)
 * ou a versão reduzida sai maior, o original segue — e o servidor diz se o
 * formato não serve.
 */
const MAX_SIDE = 2000;
const QUALITY = 0.82;

export async function prepareReceipt(file: File): Promise<File> {
  if (!file.type.startsWith("image/")) return file;

  try {
    const bitmap = await createImageBitmap(file);
    const scale = Math.min(1, MAX_SIDE / Math.max(bitmap.width, bitmap.height));
    const canvas = document.createElement("canvas");
    canvas.width = Math.round(bitmap.width * scale);
    canvas.height = Math.round(bitmap.height * scale);

    const context = canvas.getContext("2d");
    if (!context) return file;

    // JPEG não tem transparência: fundo branco, senão print com alfa vira preto.
    context.fillStyle = "#fff";
    context.fillRect(0, 0, canvas.width, canvas.height);
    context.drawImage(bitmap, 0, 0, canvas.width, canvas.height);
    bitmap.close();

    const blob = await new Promise<Blob | null>((resolve) =>
      canvas.toBlob(resolve, "image/jpeg", QUALITY),
    );

    if (!blob || (blob.size >= file.size && scale === 1)) return file;

    const name = file.name.replace(/\.[^.]+$/, "") || "comprovante";
    return new File([blob], `${name}.jpg`, { type: "image/jpeg" });
  } catch {
    return file;
  }
}
