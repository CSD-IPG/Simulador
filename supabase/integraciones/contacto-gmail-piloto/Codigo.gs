const BUZON_ESCUELA = 'escuela.gestion@ipg.cl';
const DESTINATARIA_PRUEBA = 'alicia.reyes@ipg.cl';
const REGISTRO_PRUEBA = 'CONTACTO_IPG_PRUEBA';

function verificarBuzonEscuela() {
  const cuenta = Session.getEffectiveUser().getEmail().trim().toLowerCase();
  if (cuenta !== BUZON_ESCUELA) {
    throw new Error('Abra el proyecto con el Gmail institucional de la Escuela.');
  }
}

function enviarPruebaContactoIPG() {
  verificarBuzonEscuela();
  const lock = LockService.getScriptLock();
  lock.waitLock(10000);
  try {
    const properties = PropertiesService.getScriptProperties();
    if (properties.getProperty(REGISTRO_PRUEBA)) {
      console.log('Ya existe un correo de prueba. Ejecute revisarRespuestaPruebaIPG.');
      return;
    }

    const reference = Utilities.getUuid().slice(0, 12);
    const subject = 'Prueba contacto IPG [' + reference + ']';
    // Si Gmail responde con un error ambiguo, conservar la referencia para revisar Enviados.
    properties.setProperty(REGISTRO_PRUEBA, JSON.stringify({ subject }));
    const mime = [
      'From: ' + BUZON_ESCUELA,
      'To: ' + DESTINATARIA_PRUEBA,
      'Subject: ' + subject,
      'MIME-Version: 1.0',
      'Content-Type: text/plain; charset=UTF-8',
      'Content-Transfer-Encoding: base64',
      '',
      Utilities.base64Encode(
        'Este es un correo de prueba del portal de Seguimiento Académico IPG. ' +
        'Responda a este mismo mensaje con el texto «Prueba recibida».',
        Utilities.Charset.UTF_8
      )
    ].join('\r\n');
    const sent = Gmail.Users.Messages.send({
      raw: Utilities.base64EncodeWebSafe(mime, Utilities.Charset.UTF_8).replace(/=+$/, '')
    }, 'me');
    if (!sent.id || !sent.threadId) throw new Error('Gmail no devolvió el identificador del hilo.');
    properties.setProperty(REGISTRO_PRUEBA, JSON.stringify({
      subject, messageId: sent.id, threadId: sent.threadId
    }));
    console.log('Correo de prueba enviado a Dirección. Asunto: ' + subject);
  } finally {
    lock.releaseLock();
  }
}

function revisarRespuestaPruebaIPG() {
  verificarBuzonEscuela();
  const lock = LockService.getScriptLock();
  lock.waitLock(10000);
  try {
    const properties = PropertiesService.getScriptProperties();
    const test = JSON.parse(properties.getProperty(REGISTRO_PRUEBA) || 'null');
    if (!test) throw new Error('Primero ejecute enviarPruebaContactoIPG.');
    if (!test.threadId) throw new Error('Envío sin confirmar. Revise Enviados por el asunto ' + test.subject + '.');
    if (test.replyId) {
      console.log('Respuesta ya registrada para este hilo.');
      return;
    }

    const thread = Gmail.Users.Threads.get('me', test.threadId, {
      format: 'metadata',
      metadataHeaders: ['From', 'Auto-Submitted', 'Precedence']
    });
    const messages = thread.messages || [];
    const original = messages.find(message => message.id === test.messageId);
    if (!original) throw new Error('No se encontró el envío original en el hilo.');

    const reply = messages.find(message =>
      message.id !== original.id &&
      Number(message.internalDate) >= Number(original.internalDate) &&
      esRespuestaDePrueba(message)
    );
    if (!reply) {
      console.log('Aún no hay respuesta válida de Dirección en el hilo de prueba.');
      return;
    }

    test.replyId = reply.id;
    properties.setProperty(REGISTRO_PRUEBA, JSON.stringify(test));
    console.log('Respuesta vinculada al envío de prueba.');
  } finally {
    lock.releaseLock();
  }
}

function esRespuestaDePrueba(message) {
  const headers = Object.fromEntries(
    (message.payload?.headers || []).map(header => [header.name.toLowerCase(), header.value.trim()])
  );
  const sender = headers.from || '';
  const address = (sender.match(/<([^<>]+)>$/)?.[1] || sender).trim().toLowerCase();
  return address === DESTINATARIA_PRUEBA &&
    (!headers['auto-submitted'] || headers['auto-submitted'].toLowerCase() === 'no') &&
    !/^(?:bulk|list|junk)$/i.test(headers.precedence || '') &&
    !(message.labelIds || []).some(label => ['DRAFT', 'SENT', 'SPAM', 'TRASH'].includes(label));
}
