unit Demo.Coro.Crypto;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  SysUtils;

/// <summary>Encrypts APlain using AES-256-CBC (PKCS7 padding) via Windows CNG BCrypt.</summary>
/// <param name="AKey">32-byte AES-256 key.</param>
/// <param name="AIv">16-byte initialization vector.</param>
/// <param name="APlain">Input plaintext bytes.</param>
/// <param name="ACipher">Receives encrypted ciphertext bytes.</param>
/// <returns>True on success.</returns>
function Aes256CbcEncrypt(const AKey, AIv, APlain: TBytes; out ACipher: TBytes): Boolean;

/// <summary>Decrypts ACipher using AES-256-CBC (PKCS7 padding) via Windows CNG BCrypt.</summary>
/// <param name="AKey">32-byte AES-256 key.</param>
/// <param name="AIv">16-byte initialization vector.</param>
/// <param name="ACipher">Input ciphertext bytes.</param>
/// <param name="APlain">Receives decrypted plaintext bytes.</param>
/// <returns>True on success.</returns>
function Aes256CbcDecrypt(const AKey, AIv, ACipher: TBytes; out APlain: TBytes): Boolean;

implementation

{$IFDEF MSWINDOWS}
const
  BCRYPT_DLL = 'bcrypt.dll';
  BCRYPT_BLOCK_PADDING = $00000001;
  BCRYPT_AES_ALGORITHM: PWideChar = 'AES';
  BCRYPT_CHAINING_MODE: PWideChar = 'ChainingMode';
  BCRYPT_CHAIN_MODE_CBC: PWideChar = 'ChainingModeCBC';

type
  BCRYPT_ALG_HANDLE = Pointer;
  BCRYPT_KEY_HANDLE = Pointer;
  NTSTATUS = LongInt;

function BCryptOpenAlgorithmProvider(out phAlgorithm: BCRYPT_ALG_HANDLE;
  pszAlgId, pszImplementation: PWideChar; dwFlags: Cardinal): NTSTATUS; stdcall;
  external BCRYPT_DLL;
function BCryptCloseAlgorithmProvider(hAlgorithm: BCRYPT_ALG_HANDLE;
  dwFlags: Cardinal): NTSTATUS; stdcall; external BCRYPT_DLL;
function BCryptSetProperty(hObject: Pointer; pszProperty: PWideChar;
  pbInput: PByte; cbInput, dwFlags: Cardinal): NTSTATUS; stdcall; external BCRYPT_DLL;
function BCryptGenerateSymmetricKey(hAlgorithm: BCRYPT_ALG_HANDLE;
  out phKey: BCRYPT_KEY_HANDLE; pbKeyObject: PByte; cbKeyObject: Cardinal;
  pbSecret: PByte; cbSecret, dwFlags: Cardinal): NTSTATUS; stdcall; external BCRYPT_DLL;
function BCryptDestroyKey(hKey: BCRYPT_KEY_HANDLE): NTSTATUS; stdcall; external BCRYPT_DLL;
function BCryptEncrypt(hKey: BCRYPT_KEY_HANDLE; pbInput: PByte; cbInput: Cardinal;
  pPaddingInfo: Pointer; pbIV: PByte; cbIV: Cardinal; pbOutput: PByte; cbOutput: Cardinal;
  out pcbResult: Cardinal; dwFlags: Cardinal): NTSTATUS; stdcall; external BCRYPT_DLL;
function BCryptDecrypt(hKey: BCRYPT_KEY_HANDLE; pbInput: PByte; cbInput: Cardinal;
  pPaddingInfo: Pointer; pbIV: PByte; cbIV: Cardinal; pbOutput: PByte; cbOutput: Cardinal;
  out pcbResult: Cardinal; dwFlags: Cardinal): NTSTATUS; stdcall; external BCRYPT_DLL;

function RunAesCbc(AEncrypt: Boolean; const AKey, AIv, AInput: TBytes;
  out AOutput: TBytes): Boolean;
var
  LAlg: BCRYPT_ALG_HANDLE;
  LKey: BCRYPT_KEY_HANDLE;
  LIvWork: array[0..15] of Byte;
  LModeBytes: Cardinal;
  LOutLen: Cardinal;
  LStatus: NTSTATUS;
  LInPtr, LOutPtr: PByte;
begin
  Result := False;
  AOutput := nil;
  if (Length(AKey) <> 32) or (Length(AIv) <> 16) then
    Exit;

  LAlg := nil;
  LKey := nil;
  LStatus := BCryptOpenAlgorithmProvider(LAlg, BCRYPT_AES_ALGORITHM, nil, 0);
  if LStatus <> 0 then
    Exit;
  try
    LModeBytes := (Length(BCRYPT_CHAIN_MODE_CBC) + 1) * SizeOf(WideChar);
    LStatus := BCryptSetProperty(LAlg, BCRYPT_CHAINING_MODE,
      PByte(BCRYPT_CHAIN_MODE_CBC), LModeBytes, 0);
    if LStatus <> 0 then
      Exit;

    LStatus := BCryptGenerateSymmetricKey(LAlg, LKey, nil, 0,
      @AKey[0], Cardinal(Length(AKey)), 0);
    if LStatus <> 0 then
      Exit;
    try
      Move(AIv[0], LIvWork[0], 16);
      if Length(AInput) > 0 then
        LInPtr := @AInput[0]
      else
        LInPtr := nil;

      LOutLen := 0;
      if AEncrypt then
        LStatus := BCryptEncrypt(LKey, LInPtr, Cardinal(Length(AInput)), nil,
          @LIvWork[0], 16, nil, 0, LOutLen, BCRYPT_BLOCK_PADDING)
      else
        LStatus := BCryptDecrypt(LKey, LInPtr, Cardinal(Length(AInput)), nil,
          @LIvWork[0], 16, nil, 0, LOutLen, BCRYPT_BLOCK_PADDING);
      if LStatus <> 0 then
        Exit;

      SetLength(AOutput, LOutLen);
      if LOutLen > 0 then
        LOutPtr := @AOutput[0]
      else
        LOutPtr := nil;

      Move(AIv[0], LIvWork[0], 16);
      if AEncrypt then
        LStatus := BCryptEncrypt(LKey, LInPtr, Cardinal(Length(AInput)), nil,
          @LIvWork[0], 16, LOutPtr, LOutLen, LOutLen, BCRYPT_BLOCK_PADDING)
      else
        LStatus := BCryptDecrypt(LKey, LInPtr, Cardinal(Length(AInput)), nil,
          @LIvWork[0], 16, LOutPtr, LOutLen, LOutLen, BCRYPT_BLOCK_PADDING);
      if LStatus <> 0 then
      begin
        AOutput := nil;
        Exit;
      end;

      SetLength(AOutput, LOutLen);
      Result := True;
    finally
      BCryptDestroyKey(LKey);
    end;
  finally
    BCryptCloseAlgorithmProvider(LAlg, 0);
  end;
end;

function Aes256CbcEncrypt(const AKey, AIv, APlain: TBytes; out ACipher: TBytes): Boolean;
begin
  Result := RunAesCbc(True, AKey, AIv, APlain, ACipher);
end;

function Aes256CbcDecrypt(const AKey, AIv, ACipher: TBytes; out APlain: TBytes): Boolean;
begin
  Result := RunAesCbc(False, AKey, AIv, ACipher, APlain);
end;
{$ELSE}
function Aes256CbcEncrypt(const AKey, AIv, APlain: TBytes; out ACipher: TBytes): Boolean;
begin
  ACipher := nil;
  Result := False;
end;

function Aes256CbcDecrypt(const AKey, AIv, ACipher: TBytes; out APlain: TBytes): Boolean;
begin
  APlain := nil;
  Result := False;
end;
{$ENDIF}

end.
