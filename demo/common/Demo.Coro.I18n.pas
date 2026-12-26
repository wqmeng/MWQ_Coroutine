unit Demo.Coro.I18n;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

/// <summary>Translates a complete English msgid through the active gettext catalog.</summary>
/// <param name="AMsgId">Complete English literal without decorative emoji.</param>
/// <returns>Translated text when available, otherwise AMsgId.</returns>
function _(const AMsgId: string): string;

/// <summary>Loads the requested locale catalog (for example 'zh_CN' or 'en').</summary>
/// <param name="ALocale">Locale folder name under demo/locale.</param>
/// <param name="ABaseDir">Directory containing the 'locale' folder.</param>
/// <returns>True when a catalog was loaded; False when falling back to English.</returns>
function SetDemoLocale(const ALocale, ABaseDir: string): Boolean;

/// <summary>Returns the currently active locale code ('en' or 'zh_CN').</summary>
function GetDemoLocale: string;

implementation

uses
  SysUtils,
  {$IFDEF FPC}
  Classes,
  gettext
  {$ELSE}
  gnugettext
  {$ENDIF}
  ;

var
  GCurrentLocale: string = 'en';
  {$IFDEF FPC}
  GMoFile: TMOFile = nil;
  {$ENDIF}

function _(const AMsgId: string): string;
begin
  {$IFDEF FPC}
  if GMoFile <> nil then
  begin
    Result := GMoFile.Translate(AMsgId);
    if Result = '' then
      Result := AMsgId;
  end
  else
    Result := AMsgId;
  {$ELSE}
  Result := gnugettext._(AMsgId);
  {$ENDIF}
end;

function SetDemoLocale(const ALocale, ABaseDir: string): Boolean;
var
  LMoPath: string;
  {$IFDEF FPC}
  LStream: TFileStream;
  {$ENDIF}
begin
  Result := False;
  GCurrentLocale := ALocale;
  {$IFDEF FPC}
  if GMoFile <> nil then
  begin
    GMoFile.Free;
    GMoFile := nil;
  end;
  if (ALocale = '') or SameText(ALocale, 'en') then
    Exit(True);
  LMoPath := IncludeTrailingPathDelimiter(ABaseDir) +
    'locale' + PathDelim + ALocale + PathDelim + 'LC_MESSAGES' + PathDelim + 'default.mo';
  if FileExists(LMoPath) then
  begin
    // Open with fmShareDenyNone so Lazarus and Delphi demos can share default.mo simultaneously.
    LStream := TFileStream.Create(LMoPath, fmOpenRead or fmShareDenyNone);
    try
      GMoFile := TMOFile.Create(LStream);
      Result := True;
    finally
      LStream.Free;
    end;
  end;
  {$ELSE}
  if (ALocale = '') or SameText(ALocale, 'en') then
  begin
    UseLanguage('en');
    Exit(True);
  end;
  LMoPath := IncludeTrailingPathDelimiter(ABaseDir) + 'locale';
  if DirectoryExists(LMoPath) then
  begin
    bindtextdomain('default', LMoPath);
    textdomain('default');
    UseLanguage(ALocale);
    Result := FileExists(IncludeTrailingPathDelimiter(LMoPath) +
      ALocale + PathDelim + 'LC_MESSAGES' + PathDelim + 'default.mo');
  end;
  {$ENDIF}
end;

function GetDemoLocale: string;
begin
  Result := GCurrentLocale;
end;

{$IFDEF FPC}
finalization
  if GMoFile <> nil then
  begin
    GMoFile.Free;
    GMoFile := nil;
  end;
{$ENDIF}

end.
